// Package gptproxy sends only OpenAI chat requests through a bundled Clash subscription.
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
	Probed(region, nodeName string, latencyMS int64, code string)
}

type AllowanceSink interface {
	Allowance(used, total, expires int64, code string)
}

type Call struct{ cancel context.CancelFunc }

func (c *Call) Cancel() { c.cancel() }

func Start(subscription, regions, authorization string, body []byte, timeoutMS int64, sink ResponseSink) *Call {
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(timeoutMS)*time.Millisecond)
	body = bytes.Clone(body)
	go func() {
		defer cancel()
		err := sendChat(ctx, routeKey{subscription, regions}, authorization, body, sink)
		sink.Finished(failureCode(ctx, err))
	}()
	return &Call{cancel: cancel}
}

func Probe(subscription, regions string, sink ProbeSink) *Call {
	ctx, cancel := context.WithTimeout(context.Background(), discoveryTime+time.Second)
	go func() {
		defer cancel()
		route, err := routes.selectRoute(ctx, routeKey{subscription, regions}, true)
		if err != nil {
			sink.Probed("", "", 0, failureCode(ctx, err))
			return
		}
		sink.Probed(route.best.region, route.best.name, route.best.latency.Milliseconds(), "")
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

func sendChat(ctx context.Context, key routeKey, authorization string, body []byte, sink ResponseSink) error {
	route, err := routes.selectRoute(ctx, key, false)
	if err != nil {
		return err
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, chatURL, bytes.NewReader(body))
	if err != nil {
		return err
	}
	request.Header.Set("Authorization", authorization)
	request.Header.Set("Content-Type", "application/json")
	client := openAIClient(route.best.spec)
	response, err := client.Do(request)
	if err != nil {
		if ctx.Err() == nil {
			routes.invalidate(route)
		}
		return err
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
				routes.invalidate(route)
			}
			return err
		}
	}
}

func rateLimitHeaders(headers http.Header) string {
	limits := make(map[string]string)
	for _, unit := range []string{"requests", "tokens", "project-tokens"} {
		for _, field := range []string{"limit", "remaining"} {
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

type route struct {
	key     routeKey
	best    measuredNode
	expires time.Time
}

type routeCache struct {
	mu       sync.Mutex
	selected *route
	refresh  singleflight.Group
}

func (c *routeCache) cached(key routeKey) *route {
	c.mu.Lock()
	defer c.mu.Unlock()
	if r := c.selected; r != nil && r.key == key && time.Now().Before(r.expires) {
		return r
	}
	return nil
}

func (c *routeCache) invalidate(previous *route) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.selected == previous {
		c.selected = nil
	}
}

func (c *routeCache) selectRoute(ctx context.Context, key routeKey, forceProbe bool) (*route, error) {
	if !forceProbe {
		if selected := c.cached(key); selected != nil {
			return selected, nil
		}
	}
	refresh := c.refresh.DoChan(key.subscription+"\n"+key.regions, func() (any, error) {
		if !forceProbe {
			if selected := c.cached(key); selected != nil {
				return selected, nil
			}
		}
		// A cancelled chat should not cancel route discovery for other waiting chats.
		discovery, cancel := context.WithTimeout(context.Background(), discoveryTime)
		defer cancel()
		nodes, err := fetchNodes(discovery, key)
		if err != nil {
			return nil, err
		}
		best := fastestNode(discovery, nodes, openAILatency)
		if best == nil {
			return nil, errRoute
		}
		selected := &route{key: key, best: *best, expires: time.Now().Add(15 * time.Minute)}
		c.mu.Lock()
		c.selected = selected
		c.mu.Unlock()
		return selected, nil
	})
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case result := <-refresh:
		if result.Err != nil {
			return nil, result.Err
		}
		return result.Val.(*route), nil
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
		if count, allowed := counts[region]; allowed && count < 16 {
			nodes = append(nodes, candidate{spec: node, name: name, region: region})
			counts[region]++
		}
	}
	if len(nodes) == 0 {
		return nil, errRegionNodes
	}
	return nodes, nil
}

func fastestNode(ctx context.Context, nodes []candidate, measure func(context.Context, nodeSpec) time.Duration) *measuredNode {
	queue := make(chan candidate, len(nodes))
	results := make(chan measuredNode, len(nodes))
	for _, node := range nodes {
		queue <- node
	}
	close(queue)
	for range min(len(nodes), 12) {
		go func() {
			for node := range queue {
				if ctx.Err() != nil {
					return
				}
				results <- measuredNode{candidate: node, latency: measure(ctx, node.spec)}
			}
		}()
	}
	var best *measuredNode
	for range nodes {
		select {
		case <-ctx.Done():
			return best
		case result := <-results:
			if result.latency > 0 && (best == nil || result.latency < best.latency) {
				best = &result
			}
		}
	}
	return best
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
