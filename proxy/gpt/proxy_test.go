package gptproxy

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestOpenAIClientRejectsOtherDestinations(t *testing.T) {
	other := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Error("non-OpenAI destination received a request")
	}))
	defer other.Close()

	_, err := openAIClient(nil).Get(other.URL)
	if !errors.Is(err, errRoute) {
		t.Fatalf("expected a blocked route, got %v", err)
	}
}

func TestSubscriptionUsesOnlySupportedStandaloneNodesInSelectedRegions(t *testing.T) {
	const yaml = `
proxies:
  - {name: JP bypass, type: direct}
  - {name: 日本 01, type: vless, server: vpn.example.org, port: 443}
  - {name: 🇺🇸 US02, type: ss, server: fallback.example.org, port: 443}
  - {name: 🇸🇬 Singapore, type: anytls, server: sg.example.org, port: 443}
  - {name: 🇩🇪 Frankfurt, type: vmess, server: de.example.org, port: 443}
  - {name: JP chained, type: ss, dialer-proxy: bypass}
  - {name: JP US uncertain, type: ss}
proxy-groups:
  - {name: public, type: select, proxies: [bypass]}
rules:
  - MATCH,DIRECT
`
	nodes, err := decodeNodes([]byte(yaml), []string{"JP", "SG"})
	if err != nil {
		t.Fatal(err)
	}
	if len(nodes) != 2 || nodes[0].name != "日本 01" || nodes[1].region != "SG" {
		t.Fatal("expected only supported standalone nodes from the selected regions")
	}
	nodes, err = decodeNodes([]byte(yaml), []string{"US", "DE"})
	if err != nil || len(nodes) != 2 || nodes[0].region != "US" || nodes[1].region != "DE" {
		t.Fatal("expected US and German nodes")
	}
}

func TestFastestNodeIgnoresUnreachableNodes(t *testing.T) {
	nodes := []candidate{
		{name: "slow", spec: nodeSpec{"latency": 75 * time.Millisecond}},
		{name: "blocked", spec: nodeSpec{"latency": time.Duration(0)}},
		{name: "fast", spec: nodeSpec{"latency": 20 * time.Millisecond}},
	}
	measured := measureNodes(context.Background(), nodes, func(_ context.Context, node nodeSpec) time.Duration {
		return node["latency"].(time.Duration)
	})
	best := selectedNode(measured, "")
	if best == nil || best.name != "fast" {
		t.Fatal("expected the reachable node with the lowest measured latency")
	}
	if best := selectedNode(measured, "slow"); best == nil || best.name != "fast" {
		t.Fatal("expected the current node to switch when its latency doubles the alternatives' average")
	}
	measured[0].latency = 39 * time.Millisecond
	if best := selectedNode(measured, "slow"); best == nil || best.name != "slow" {
		t.Fatal("expected the current node to remain active below the threshold")
	}
}

func TestFailoverSelectsFastestRemainingNode(t *testing.T) {
	key := routeKey{"subscription", "DE,US"}
	nodes := []measuredNode{
		{candidate: candidate{name: "active"}, latency: 40 * time.Millisecond},
		{candidate: candidate{name: "backup"}, latency: 35 * time.Millisecond},
		{candidate: candidate{name: "fast"}, latency: 20 * time.Millisecond},
	}
	cache := routeCache{states: map[routeKey]*routeState{key: {nodes: nodes, active: &nodes[0]}}}
	if next, ok := cache.failover(key, nodes[0]); !ok || next.name != "fast" {
		t.Fatal("failed node was not replaced by the fastest reachable node")
	}
	if cache.current(key).nodes[0].latency != 0 || nodes[0].latency == 0 {
		t.Fatal("old snapshots must stay intact when marking a node unavailable")
	}
}

func TestRateLimitHeadersKeepZeroAndReset(t *testing.T) {
	headers := http.Header{}
	headers.Set("X-RateLimit-Remaining-Requests", "0")
	headers.Set("X-RateLimit-Reset-Requests", "1m15s")
	if got := rateLimitHeaders(headers); got != `{"x-ratelimit-remaining-requests":"0","x-ratelimit-reset-requests":"1m15s"}` {
		t.Fatalf("unexpected rate limits: %s", got)
	}
}

func TestVPNAllowanceFromSubscriptionHeader(t *testing.T) {
	used, total, expires, err := parseAllowance("upload=10; download=90; total=120; expire=1800000000")
	if err != nil || used != 100 || total != 120 || expires != 1800000000 {
		t.Fatal("subscription quota did not reflect upload and download")
	}
	used, total, _, err = parseAllowance("download=90; total=120")
	if err != nil || used != -1 || total != 120 {
		t.Fatal("missing upload must not be counted as zero")
	}
}
