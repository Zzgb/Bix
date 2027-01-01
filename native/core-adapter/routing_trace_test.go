package coreadapter

import (
	"context"
	"encoding/json"
	"fmt"
	"net/netip"
	"reflect"
	"testing"
	"time"

	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
)

func readRoutingTrace(t *testing.T, e *Engine, options routingTraceOptions) routingTraceResult {
	t.Helper()
	options.Revision, options.ProfileID, options.ExpectedInstanceID = e.revision, e.traffic.profile, e.instanceID
	reply := featureCall(t, e, "core.rules.trace", options)
	if !reply.OK {
		t.Fatalf("追踪失败：%+v", reply.Error)
	}
	data, err := json.Marshal(reply.Data)
	if err != nil {
		t.Fatal(err)
	}
	var result routingTraceResult
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err)
	}
	return result
}

func TestRoutingTraceUsesLiveRulesAndLeavesCountersUntouched(t *testing.T) {
	upstream, connections := startSocksUpstream(t)
	e := featureEngine(t, fmt.Sprintf(`
proxies:
  - {name: TestNode, type: socks5, server: 127.0.0.1, port: %d, udp: false}
  - {name: SwitchRules, type: rematch, target-sub-rule: secondary}
proxy-groups:
  - {name: Selected, type: select, proxies: [TestNode, DIRECT]}
rule-providers:
  domains: {type: inline, behavior: domain, payload: ['+.example.test']}
sub-rules:
  shortcut: ['DST-PORT,444,Selected']
  secondary: ['AND,((NETWORK,tcp),(DST-PORT,8443)),Selected', 'MATCH,REJECT']
rules:
  - 'DOMAIN,api.example.test,PASS'
  - 'RULE-SET,domains,Selected'
  - 'DOMAIN,rematch.test,SwitchRules'
  - 'SUB-RULE,(NETWORK,tcp),shortcut'
  - 'NETWORK,udp,TestNode'
  - 'MATCH,DIRECT'
`, upstream.Port))

	first := readRoutingTrace(t, e, routingTraceOptions{Host: "Api.Example.Test."})
	if first.MatchedRule == nil || first.MatchedRule.Index != 1 || first.MatchedRule.Payload != "domains" ||
		first.Outbound != "Selected" || first.InstanceID != e.instanceID ||
		!reflect.DeepEqual(first.Chain, []string{"Selected", "TestNode"}) ||
		len(first.Steps) != 2 || first.Steps[0].Status != "pass" {
		t.Fatalf("规则集、PASS 和策略组结果不正确：%+v", first)
	}

	proxyRematch := readRoutingTrace(t, e, routingTraceOptions{Host: "rematch.test", Port: 8443})
	if proxyRematch.MatchedRule == nil || proxyRematch.MatchedRule.SubRule != "secondary" ||
		proxyRematch.MatchedRule.Index != 0 || proxyRematch.Outbound != "Selected" ||
		len(proxyRematch.Steps) != 4 || proxyRematch.Steps[2].Status != "rematch" {
		t.Fatalf("切换子规则分支后的结果不正确：%+v", proxyRematch)
	}

	nested := readRoutingTrace(t, e, routingTraceOptions{Host: "other.test", Port: 444})
	if nested.MatchedRule == nil || nested.MatchedRule.Index != 3 || nested.Outbound != "Selected" {
		t.Fatalf("SUB-RULE 应保留顶层来源：%+v", nested)
	}

	udp := readRoutingTrace(t, e, routingTraceOptions{Host: "203.0.113.8", Network: "udp"})
	if udp.MatchedRule == nil || udp.MatchedRule.Index != 5 || udp.Outbound != "DIRECT" ||
		len(udp.Steps) != 6 || udp.Steps[4].Status != "udp-unsupported" {
		t.Fatalf("UDP 不可用的出站应继续匹配：%+v", udp)
	}

	e.current.Rules[1].(C.RuleWrapper).SetDisabled(true)
	disabled := readRoutingTrace(t, e, routingTraceOptions{Host: "api.example.test"})
	if disabled.MatchedRule == nil || disabled.MatchedRule.Index != 5 || disabled.Steps[1].Status != "disabled" {
		t.Fatalf("追踪没有使用运行规则开关：%+v", disabled)
	}
	for _, mode := range []string{"direct", "global"} {
		if reply := featureCall(t, e, "core.mode", map[string]string{"mode": mode}); !reply.OK {
			t.Fatalf("切换模式失败：%+v", reply.Error)
		}
		traced := readRoutingTrace(t, e, routingTraceOptions{Host: "api.example.test"})
		if traced.Mode != mode || traced.MatchedRule != nil || len(traced.Steps) != 0 || traced.Outbound == "" {
			t.Fatalf("追踪忽略了内核模式：%+v", traced)
		}
	}
	for _, rule := range e.current.Rules {
		wrapped := rule.(C.RuleWrapper)
		if wrapped.HitCount() != 0 || wrapped.MissCount() != 0 {
			t.Fatalf("追踪污染了 %s 的命中记录", wrapped.Payload())
		}
	}
	if connections.Load() != 0 {
		t.Fatal("追踪不应建立代理连接")
	}
}

func TestRoutingPresetAndExactProviderNodeGroup(t *testing.T) {
	e := featureEngine(t, `
proxies:
  - {name: Local, type: socks5, server: 127.0.0.1, port: 9}
proxy-providers:
  Source:
    type: inline
    payload:
      - {name: 'Node (A)|.', type: socks5, server: 127.0.0.1, port: 9}
      - {name: 'Node (A)|.extra', type: socks5, server: 127.0.0.1, port: 9}
proxy-groups:
  - {name: Original, type: select, use: [Source]}
  - {name: Mine, type: select, proxies: [Local], use: [Source], filter: '\A(?:Node \(A\)\|\.)\z', empty-fallback: REJECT}
rule-providers:
  nodex-preset-youtube:
    type: inline
    behavior: classical
    payload: ['DOMAIN-SUFFIX,youtube.com', 'DOMAIN-SUFFIX,youtu.be']
rules: ['RULE-SET,nodex-preset-youtube,Mine', 'MATCH,DIRECT']
`)
	state := e.snapshotLocked()
	for _, group := range state.Groups {
		switch group.Name {
		case "Mine":
			if !reflect.DeepEqual(group.All, []string{"Local", "Node (A)|."}) {
				t.Fatalf("自定义组错误引入未选择节点：%v", group.All)
			}
		case "Original":
			if len(group.All) != 2 {
				t.Fatalf("机场组成员不应受自定义组影响：%v", group.All)
			}
		}
	}
	found := false
	for _, node := range state.Nodes {
		if node.Name == "Node (A)|." {
			found = node.ProviderName == "Source"
		}
	}
	if !found {
		t.Fatal("订阅节点的代理集合来源未带入快照")
	}
	match := readRoutingTrace(t, e, routingTraceOptions{Host: "www.youtube.com"})
	if match.Outbound != "Mine" || match.MatchedRule == nil || match.MatchedRule.Payload != "nodex-preset-youtube" {
		t.Fatalf("内置规则集未匹配到自定义组：%+v", match)
	}
}

type routingTraceTestResolver struct {
	resolver.Resolver
	done    chan struct{}
	started chan string
}

func (r *routingTraceTestResolver) Invalid() bool { return true }

func (r *routingTraceTestResolver) LookupIP(ctx context.Context, host string) ([]netip.Addr, error) {
	return r.LookupIPv4(ctx, host)
}

func (r *routingTraceTestResolver) LookupIPv4(ctx context.Context, host string) ([]netip.Addr, error) {
	r.started <- host
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-r.done:
		return []netip.Addr{netip.MustParseAddr("203.0.113.7")}, nil
	}
}

func TestRoutingTraceResolvesOnlyForMatchingIPRules(t *testing.T) {
	e := featureEngine(t, "rules: ['DOMAIN,domain-only.test,DIRECT', 'IP-CIDR,203.0.113.0/24,REJECT', 'MATCH,DIRECT']\n")
	dns := &routingTraceTestResolver{done: make(chan struct{}), started: make(chan string, 2)}
	previous := resolver.DefaultResolver
	resolver.DefaultResolver = dns
	resolver.NodexPublishDNS()
	t.Cleanup(func() {
		resolver.DefaultResolver = previous
		resolver.NodexPublishDNS()
	})

	domainOnly := readRoutingTrace(t, e, routingTraceOptions{Host: "domain-only.test"})
	supplied := readRoutingTrace(t, e, routingTraceOptions{Host: "domain-only-address.test", DestinationIP: "203.0.113.12"})
	if domainOnly.MatchedRule == nil || domainOnly.MatchedRule.Index != 0 ||
		supplied.MatchedRule == nil || supplied.MatchedRule.Index != 1 || supplied.ResolvedIP != "203.0.113.12" {
		t.Fatalf("无需解析的匹配不正确：%+v %+v", domainOnly, supplied)
	}
	select {
	case host := <-dns.started:
		t.Fatalf("此处无需解析：%s", host)
	default:
	}

	done := make(chan string, 1)
	go func() { done <- e.Invoke("core.rules.trace", `{"host":"need-address.test","revision":"feature"}`) }()
	select {
	case host := <-dns.started:
		if host != "need-address.test" {
			t.Fatalf("查询了意外域名：%s", host)
		}
	case <-time.After(time.Second):
		t.Fatal("IP 规则没有触发 DNS 查询")
	}
	if !e.mu.TryLock() {
		t.Fatal("DNS 查询期间锁住了内核生命周期")
	}
	e.mu.Unlock()
	close(dns.done)
	var result struct {
		OK   bool               `json:"ok"`
		Data routingTraceResult `json:"data"`
	}
	select {
	case raw := <-done:
		if err := json.Unmarshal([]byte(raw), &result); err != nil || !result.OK || result.Data.ResolvedIP != "203.0.113.7" ||
			result.Data.MatchedRule == nil || result.Data.MatchedRule.Index != 1 || result.Data.Outbound != "REJECT" {
			t.Fatalf("DNS 查询后的归路不正确：%s", raw)
		}
	case <-time.After(time.Second):
		t.Fatal("追踪未返回 DNS 结果")
	}
	stale := featureCall(t, e, "core.rules.trace", routingTraceOptions{
		Revision: "feature", ExpectedInstanceID: "stale", Host: "domain-only.test",
	})
	if stale.OK || stale.Error == nil || stale.Error.Code != "PROFILE_CHANGED" {
		t.Fatalf("内核实例校验不正确：%+v", stale)
	}
}

func TestRoutingTraceAcceptsFullURLAndLongHost(t *testing.T) {
	const host = "eo.api.anich.sends.eu.org.cdn.cloudflare.net"
	e := featureEngine(t, `
rules:
  - 'DOMAIN-SUFFIX,cdn.cloudflare.net,DIRECT'
  - 'MATCH,REJECT'
`)
	inputs := []string{
		host,
		"https://" + host + "/bangumi/search?keyword=CLANNAD&skip=0&res=true",
		"HTTPS://" + host + ":8443/path?q=1#fragment",
	}
	for _, input := range inputs {
		result := readRoutingTrace(t, e, routingTraceOptions{Host: input})
		if result.Outbound != "DIRECT" || result.MatchedRule == nil || result.MatchedRule.Payload != "cdn.cloudflare.net" {
			t.Fatalf("输入 %q 未按主机名匹配到直连规则：%+v", input, result)
		}
	}
	_, err := (&routingTraceOptions{Host: "https:///missing-host", Revision: "feature"}).metadata()
	if err == nil {
		t.Fatal("缺少主机名的 URL 应该被拒绝")
	}
}
