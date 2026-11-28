// Package gptproxy routes OpenAI requests through a Clash subscription.
package gptproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"math"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/netip"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
	"go.yaml.in/yaml/v3"
	"golang.org/x/sync/singleflight"
)

const (
	openAIHost    = "api.openai.com"
	openAIAddress = openAIHost + ":443"
	chatURL       = "https://" + openAIHost + "/v1/chat/completions"
	responsesURL  = "https://" + openAIHost + "/v1/responses"
	probeURL      = "https://" + openAIHost + "/v1/models"
	maxResponse   = 2_000_000
	maxConfig     = 2 << 20
	discoveryTime = 36 * time.Second
)

var (
	errSubscription = errors.New("subscription")
	errNodes        = errors.New("nodes")
	errRegionNodes  = errors.New("region_nodes")
	errAllowance    = errors.New("allowance")
	errRoute        = errors.New("route")
	errResponseSize = errors.New("response_size")
	routes          routeCache
)

func init() {
	log.SetLevel(log.SILENT)
}

// ResponseSink receives a single header, ordered body chunks, and one completion.
// A non-empty completion code describes a transport failure, never a secret.
type ResponseSink interface {
	Headers(status int, contentType, rateLimits string)
	BodyChunk(data []byte)
	Finished(code string)
}

type ProbeSink interface {
	Probed(snapshot, code string)
}

type AllowanceSink interface {
	Allowance(used, total, expires int64, code string)
}

type Call struct{ cancel context.CancelFunc }

func (c *Call) Cancel() { c.cancel() }

func Start(subscription, regions, authorization string, body []byte, timeoutMS int64, sink ResponseSink) *Call {
	return startRequest(routeKey{subscription, regions}, http.MethodPost, chatURL, authorization, body, timeoutMS, sink)
}

func StartResponses(subscription, regions, authorization string, body []byte, timeoutMS int64, sink ResponseSink) *Call {
	return startRequest(routeKey{subscription, regions}, http.MethodPost, responsesURL, authorization, body, timeoutMS, sink)
}

func ListModels(subscription, regions, authorization string, sink ResponseSink) *Call {
	return startRequest(routeKey{subscription, regions}, http.MethodGet, probeURL, authorization, nil, 45000, sink)
}

func startRequest(key routeKey, method, endpoint, authorization string, body []byte, timeoutMS int64, sink ResponseSink) *Call {
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeoutMS)*time.Millisecond)
	body = bytes.Clone(body)
	go func() {
		defer cancel()
		err := sendRequest(ctx, key, method, endpoint, authorization, body, sink)
		sink.Finished(failureCode(ctx, err))
	}()
	return &Call{cancel: cancel}
}

func Probe(subscription, regions string, refresh bool, sink ProbeSink) *Call {
	ctx, cancel := context.WithTimeout(context.Background(), discoveryTime+time.Second)
	go func() {
		defer cancel()
		key := routeKey{subscription, regions}
		state := routes.current(key)
		var err error
		if refresh || state == nil {
			state, err = routes.inspect(ctx, key, true)
		}
		var snapshot string
		if state != nil {
			snapshot = state.json()
		}
		sink.Probed(snapshot, failureCode(ctx, err))
	}()
	return &Call{cancel: cancel}
}

func ReadAllowance(subscription string, sink AllowanceSink) *Call {
	ctx, cancel := context.WithTimeout(context.Background(), 14*time.Second)
	go func() {
		defer cancel()
		response, err := fetchSubscription(ctx, subscription)
		if err != nil {
			sink.Allowance(-1, -1, -1, failureCode(ctx, err))
			return
		}
		defer response.Body.Close()
		used, total, expires, err := parseAllowance(response.Header.Get("Subscription-Userinfo"))
		sink.Allowance(used, total, expires, failureCode(ctx, err))
	}()
	return &Call{cancel: cancel}
}

func failureCode(ctx context.Context, err error) string {
	switch {
	case err == nil:
		return ""
	case ctx.Err() == context.Canceled:
		return "cancelled"
	case ctx.Err() == context.DeadlineExceeded:
		return "timeout"
	case errors.Is(err, errSubscription):
		return errSubscription.Error()
	case errors.Is(err, errNodes):
		return errNodes.Error()
	case errors.Is(err, errRegionNodes):
		return errRegionNodes.Error()
	case errors.Is(err, errAllowance):
		return errAllowance.Error()
	case errors.Is(err, errRoute):
		return errRoute.Error()
	case errors.Is(err, errResponseSize):
		return errResponseSize.Error()
	default:
		return "connection"
	}
}

func sendRequest(ctx context.Context, key routeKey, method, endpoint, authorization string, body []byte, sink ResponseSink) error {
	state, err := routes.inspect(ctx, key, false)
	if err != nil {
		return err
	}
	if state.active == nil {
		return errRoute
	}
	node := *state.active
	response, retry, err := openAIRequest(ctx, node, method, endpoint, authorization, body)
	if err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		next, changed := routes.failover(key, node)
		if !retry || !changed {
			return errRoute
		}
		node = next
		response, _, err = openAIRequest(ctx, node, method, endpoint, authorization, body)
		if err != nil {
			if ctx.Err() == nil {
				routes.failover(key, node)
			}
			return errRoute
		}
	}
	defer response.Body.Close()
	sink.Headers(response.StatusCode, response.Header.Get("Content-Type"), rateLimitHeaders(response.Header))

	buffer := make([]byte, 8192)
	total := 0
	for {
		n, err := response.Body.Read(buffer)
		total += n
		if total > maxResponse {
			return errResponseSize
		}
		if n > 0 {
			sink.BodyChunk(bytes.Clone(buffer[:n]))
		}
		if err == io.EOF {
			return nil
		}
		if err != nil {
			if ctx.Err() == nil {
				routes.failover(key, node)
				return errRoute
			}
			return err
		}
	}
}

func openAIRequest(ctx context.Context, node measuredNode, method, endpoint, authorization string, body []byte) (*http.Response, bool, error) {
	var writing sync.Once
	wrote := make(chan struct{})
	trace := &httptrace.ClientTrace{
		WroteHeaders: func() { writing.Do(func() { close(wrote) }) },
	}
	request, err := http.NewRequestWithContext(httptrace.WithClientTrace(ctx, trace), method, endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, false, err
	}
	request.Header.Set("Authorization", authorization)
	if method == http.MethodPost {
		request.Header.Set("Content-Type", "application/json")
	}
	response, err := openAIClient(node.spec).Do(request)
	if err != nil {
		select {
		case <-wrote:
			return nil, method == http.MethodGet, err
		default:
			return nil, true, err
		}
	}
	if response.StatusCode == http.StatusProxyAuthRequired || regionBlocked(response) {
		response.Body.Close()
		return nil, true, errRoute
	}
	return response, false, nil
}

func regionBlocked(response *http.Response) bool {
	if response.StatusCode != http.StatusForbidden {
		return false
	}
	// Restore the bytes for ordinary API errors that should reach the caller.
	prefix, _ := io.ReadAll(io.LimitReader(response.Body, 8192))
	response.Body = replayBody{Reader: io.MultiReader(bytes.NewReader(prefix), response.Body), Closer: response.Body}
	var problem struct {
		Error struct{ Code string }
	}
	return json.Unmarshal(prefix, &problem) == nil && problem.Error.Code == "unsupported_country_region_territory"
}

type replayBody struct {
	io.Reader
	io.Closer
}

func rateLimitHeaders(headers http.Header) string {
	limits := make(map[string]string)
	for _, unit := range []string{"requests", "tokens", "project-tokens"} {
		for _, field := range []string{"limit", "remaining", "reset"} {
			name := "x-ratelimit-" + field + "-" + unit
			if value := headers.Get(name); value != "" {
				limits[name] = value
			}
		}
	}
	if len(limits) == 0 {
		return ""
	}
	data, _ := json.Marshal(limits)
	return string(data)
}

func parseAllowance(header string) (used, total, expires int64, err error) {
	amounts := make(map[string]int64)
	for _, field := range strings.Split(header, ";") {
		key, value, found := strings.Cut(field, "=")
		if count, e := strconv.ParseInt(strings.TrimSpace(value), 10, 64); found && e == nil && count >= 0 {
			amounts[strings.ToLower(strings.TrimSpace(key))] = count
		}
	}
	used, total, expires = -1, -1, -1
	up, hasUpload := amounts["upload"]
	down, hasDownload := amounts["download"]
	if hasUpload && hasDownload && up <= math.MaxInt64-down {
		used = up + down
	}
	if count, ok := amounts["total"]; ok {
		total = count
	}
	if epoch, ok := amounts["expire"]; ok && epoch <= 253402300799 {
		expires = epoch
	}
	if used < 0 && total < 0 && expires < 0 {
		err = errAllowance
	}
	return
}

type nodeSpec map[string]any

type candidate struct {
	spec   nodeSpec
	name   string
	region string
}

type measuredNode struct {
	candidate
	latency time.Duration
}

type routeKey struct {
	subscription string
	regions      string
}

type routeState struct {
	active    *measuredNode
	nodes     []measuredNode
	fetchedAt time.Time
	checkedAt time.Time
}

func (r *routeState) json() string {
	type result struct {
		Name      string `json:"name"`
		Region    string `json:"region"`
		LatencyMS *int64 `json:"latencyMS"`
	}
	snapshot := struct {
		Active    string   `json:"active"`
		Nodes     []result `json:"nodes"`
		CheckedAt float64  `json:"checkedAt"`
	}{Nodes: make([]result, 0, len(r.nodes)), CheckedAt: float64(r.checkedAt.UnixMilli()) / 1000}
	if r.active != nil {
		snapshot.Active = r.active.name
	}
	for _, node := range r.nodes {
		row := result{Name: node.name, Region: node.region}
		if node.latency > 0 {
			ms := max(1, node.latency.Milliseconds())
			row.LatencyMS = &ms
		}
		snapshot.Nodes = append(snapshot.Nodes, row)
	}
	data, _ := json.Marshal(snapshot)
	return string(data)
}

type routeCache struct {
	mu      sync.Mutex
	states  map[routeKey]*routeState
	refresh singleflight.Group
}

func (c *routeCache) current(key routeKey) *routeState {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.states[key]
}

func (c *routeCache) failover(key routeKey, failed measuredNode) (measuredNode, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	current := c.states[key]
	if current == nil {
		return measuredNode{}, false
	}
	next := *current
	next.nodes = append([]measuredNode(nil), current.nodes...)
	for i := range next.nodes {
		if next.nodes[i].name == failed.name {
			next.nodes[i].latency = 0
			break
		}
	}
	if next.active == nil || next.active.name == failed.name {
		next.active = selectedNode(next.nodes, "")
	}
	c.states[key] = &next
	if next.active != nil {
		return *next.active, true
	}
	return measuredNode{}, false
}

func (c *routeCache) inspect(ctx context.Context, key routeKey, refresh bool) (*routeState, error) {
	if !refresh {
		if state := c.current(key); state != nil && state.active != nil &&
			time.Since(state.checkedAt) < 75*time.Second {
			return state, nil
		}
	}
	pending := c.refresh.DoChan(key.subscription+"\n"+key.regions, func() (any, error) {
		// One cancelled caller must not interrupt probes awaited by other requests.
		discovery, cancel := context.WithTimeout(context.Background(), discoveryTime)
		defer cancel()
		previous := c.current(key)
		var nodes []candidate
		var fetchedAt time.Time
		if previous == nil || time.Since(previous.fetchedAt) >= 5*time.Minute {
			var err error
			nodes, err = fetchNodes(discovery, key)
			if err == nil {
				fetchedAt = time.Now()
			} else if previous == nil || errors.Is(err, errRegionNodes) || errors.Is(err, errNodes) {
				c.mu.Lock()
				delete(c.states, key)
				c.mu.Unlock()
				return nil, err
			}
		}
		if len(nodes) == 0 && previous != nil {
			for _, node := range previous.nodes {
				nodes = append(nodes, node.candidate)
			}
			fetchedAt = previous.fetchedAt
		}
		measured := measureNodes(discovery, nodes, openAILatency)
		c.mu.Lock()
		defer c.mu.Unlock()
		var activeName string
		if last := c.states[key]; last != nil && last.active != nil {
			activeName = last.active.name
		}
		state := &routeState{
			active: selectedNode(measured, activeName), nodes: measured, fetchedAt: fetchedAt, checkedAt: time.Now(),
		}
		if c.states == nil {
			c.states = make(map[routeKey]*routeState)
		}
		if _, exists := c.states[key]; !exists && len(c.states) >= 4 {
			var oldestKey routeKey
			var oldest *routeState
			for k, cached := range c.states {
				if oldest == nil || cached.checkedAt.Before(oldest.checkedAt) {
					oldestKey, oldest = k, cached
				}
			}
			delete(c.states, oldestKey)
		}
		c.states[key] = state
		return state, nil
	})
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case result := <-pending:
		if result.Err != nil {
			return nil, result.Err
		}
		return result.Val.(*routeState), nil
	}
}

func fetchNodes(ctx context.Context, key routeKey) ([]candidate, error) {
	response, err := fetchSubscription(ctx, key.subscription)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, maxConfig+1))
	if err != nil || len(data) > maxConfig {
		return nil, errSubscription
	}
	return decodeNodes(data, strings.Split(key.regions, ","))
}

func fetchSubscription(ctx context.Context, subscription string) (*http.Response, error) {
	address, err := url.Parse(subscription)
	if err != nil || address.Scheme != "https" || address.Hostname() == "" || address.User != nil || address.Fragment != "" {
		return nil, errSubscription
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, subscription, nil)
	if err != nil {
		return nil, errSubscription
	}
	request.Header.Set("User-Agent", "clash-verge/v2")
	client := http.Client{
		Transport:     &http.Transport{DisableKeepAlives: true},
		CheckRedirect: stopRedirect,
		Timeout:       12 * time.Second,
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, errSubscription
	}
	if response.StatusCode != http.StatusOK {
		response.Body.Close()
		return nil, errSubscription
	}
	return response, nil
}

var regionPatterns = []struct {
	code  string
	match *regexp.Regexp
}{
	{"JP", regexp.MustCompile(`(?i)🇯🇵|日本|东京|東京|大阪|Japan|Tokyo|Osaka|(?:^|[^a-z])JP(?:[^a-z]|$)`)},
	{"US", regexp.MustCompile(`(?i)🇺🇸|美国|美國|硅谷|矽谷|洛杉矶|洛杉磯|西雅图|西雅圖|纽约|紐約|United\s+States|Los\s+Angeles|Seattle|New\s+York|(?:^|[^a-z])USA?(?:[^a-z]|$)`)},
	{"SG", regexp.MustCompile(`(?i)🇸🇬|新加坡|狮城|獅城|Singapore|(?:^|[^a-z])SG(?:[^a-z]|$)`)},
	{"DE", regexp.MustCompile(`(?i)🇩🇪|德国|德國|法兰克福|法蘭克福|柏林|Germany|Deutschland|Frankfurt|Berlin|(?:^|[^a-z])DE(?:[^a-z]|$)`)},
}

func nodeRegion(name string) string {
	region := ""
	for _, pattern := range regionPatterns {
		if pattern.match.MatchString(name) {
			if region != "" {
				return ""
			}
			region = pattern.code
		}
	}
	return region
}

func decodeNodes(data []byte, regions []string) ([]candidate, error) {
	var config struct {
		Proxies []nodeSpec `yaml:"proxies"`
	}
	if yaml.Unmarshal(data, &config) != nil || len(config.Proxies) == 0 {
		return nil, errNodes
	}
	counts := make(map[string]int, len(regions))
	for _, region := range regions {
		if region != "" {
			counts[region] = 0
		}
	}
	var nodes []candidate
	seen := make(map[string]bool)
	for _, node := range config.Proxies {
		if chain, ok := node["dialer-proxy"]; ok && chain != "" {
			continue
		}
		kind, _ := node["type"].(string)
		switch kind {
		case "vless", "vmess", "ss", "trojan", "anytls", "hysteria2", "http", "socks5":
		default:
			continue
		}
		name, _ := node["name"].(string)
		region := nodeRegion(name)
		if count, allowed := counts[region]; allowed && count < 16 && !seen[name] {
			seen[name] = true
			nodes = append(nodes, candidate{spec: node, name: name, region: region})
			counts[region]++
		}
	}
	if len(nodes) == 0 {
		return nil, errRegionNodes
	}
	return nodes, nil
}

func measureNodes(ctx context.Context, nodes []candidate, measure func(context.Context, nodeSpec) time.Duration) []measuredNode {
	type measurement struct {
		index   int
		latency time.Duration
	}
	queue := make(chan int, len(nodes))
	results := make(chan measurement, len(nodes))
	measured := make([]measuredNode, len(nodes))
	for i, node := range nodes {
		queue <- i
		measured[i].candidate = node
	}
	close(queue)
	for range min(len(nodes), 12) {
		go func() {
			for i := range queue {
				if ctx.Err() != nil {
					return
				}
				results <- measurement{i, measure(ctx, nodes[i].spec)}
			}
		}()
	}
	for range nodes {
		select {
		case <-ctx.Done():
			return measured
		case result := <-results:
			measured[result.index].latency = result.latency
		}
	}
	return measured
}

func selectedNode(nodes []measuredNode, activeName string) *measuredNode {
	var active, fastest *measuredNode
	var total time.Duration
	var reachable int
	for i := range nodes {
		node := &nodes[i]
		if node.latency <= 0 {
			continue
		}
		total += node.latency
		reachable++
		if node.name == activeName {
			active = node
		}
		if fastest == nil || node.latency < fastest.latency {
			fastest = node
		}
	}
	if active == nil || active == fastest {
		return fastest
	}
	if active.latency >= 2*((total-active.latency)/time.Duration(reachable-1)) {
		return fastest
	}
	return active
}

func openAILatency(ctx context.Context, node nodeSpec) time.Duration {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, probeURL, nil)
	if err != nil {
		return 0
	}
	started := time.Now()
	response, err := openAIClient(node).Do(request)
	if err != nil {
		return 0
	}
	response.Body.Close()
	// OpenAI answers an unauthenticated request from a working route with 401.
	if response.StatusCode != http.StatusUnauthorized {
		return 0
	}
	return time.Since(started)
}

func stopRedirect(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }

func openAIClient(node nodeSpec) *http.Client {
	return &http.Client{
		CheckRedirect: stopRedirect,
		Transport: &http.Transport{
			DisableKeepAlives:   true,
			TLSHandshakeTimeout: 10 * time.Second,
			DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
				if network != "tcp" || address != openAIAddress {
					return nil, errRoute
				}
				ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
				defer cancel()
				proxy, err := adapter.ParseProxy(node, adapter.WithDialerForAPI(&systemDialer{}))
				if err != nil {
					return nil, errRoute
				}
				conn, err := proxy.DialContext(ctx, &C.Metadata{NetWork: C.TCP, Host: openAIHost, DstPort: 443})
				if err != nil {
					proxy.Close()
					return nil, errRoute
				}
				return &proxyConn{Conn: conn, proxy: proxy}, nil
			},
		},
	}
}

// Resolve the subscription's proxy servers using the system. OpenAI's hostname
// stays in the tunnel metadata, so the selected node resolves the destination.
type systemDialer struct{ net.Dialer }

func (systemDialer) ListenPacket(ctx context.Context, network, address string, _ netip.AddrPort) (net.PacketConn, error) {
	var config net.ListenConfig
	return config.ListenPacket(ctx, network, address)
}

type proxyConn struct {
	net.Conn
	proxy C.Proxy
	once  sync.Once
}

func (c *proxyConn) Close() error {
	err := c.Conn.Close()
	c.once.Do(func() { _ = c.proxy.Close() })
	return err
}
