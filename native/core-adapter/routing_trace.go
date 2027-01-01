package coreadapter

import (
	"context"
	"math/rand/v2"
	"net/netip"
	"net/url"
	"strings"
	"unicode"

	"github.com/metacubex/mihomo/component/resolver"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
	"go.yaml.in/yaml/v3"
	"golang.org/x/net/idna"
)

type routingTraceOptions struct {
	Revision           string `json:"revision"`
	ProfileID          string `json:"profileId"`
	ExpectedInstanceID string `json:"expectedInstanceId,omitempty"`
	Host               string `json:"host"`
	Port               uint16 `json:"port,omitempty"`
	Network            string `json:"network,omitempty"`
	Inbound            string `json:"inbound,omitempty"`
	Process            string `json:"process,omitempty"`
	ProcessPath        string `json:"processPath,omitempty"`
	SourceIP           string `json:"sourceIp,omitempty"`
	SourcePort         uint16 `json:"sourcePort,omitempty"`
	InboundPort        uint16 `json:"inboundPort,omitempty"`
	InboundName        string `json:"inboundName,omitempty"`
	DestinationIP      string `json:"destinationIp,omitempty"`
}

type routingTraceRule struct {
	Index   int    `json:"index"`
	Type    string `json:"type"`
	Payload string `json:"payload"`
	Adapter string `json:"adapter"`
	SubRule string `json:"subRule,omitempty"`
}

type routingTraceStep struct {
	routingTraceRule
	Status string `json:"status"`
}

type routingTraceResult struct {
	Mode         string             `json:"mode"`
	Revision     string             `json:"revision"`
	ProfileID    string             `json:"profileId"`
	InstanceID   string             `json:"instanceId"`
	Host         string             `json:"host"`
	Port         uint16             `json:"port"`
	Network      string             `json:"network"`
	ResolvedIP   string             `json:"resolvedIp,omitempty"`
	DNSAttempted bool               `json:"dnsAttempted,omitempty"`
	DNSError     string             `json:"dnsError,omitempty"`
	Outbound     string             `json:"outbound"`
	Chain        []string           `json:"chain"`
	MatchedRule  *routingTraceRule  `json:"matchedRule,omitempty"`
	Steps        []routingTraceStep `json:"steps"`
	OmittedSteps int                `json:"omittedSteps,omitempty"`
}

const maxRoutingTraceSteps = 100

type routingTraceLookup func(context.Context, string) ([]netip.Addr, error)

func traceAddress(value string) (netip.Addr, error) {
	value = strings.TrimSpace(value)
	if strings.HasPrefix(value, "[") && strings.HasSuffix(value, "]") {
		value = value[1 : len(value)-1]
	}
	address, err := netip.ParseAddr(value)
	if err != nil || address.Zone() != "" {
		return netip.Addr{}, failure("INVALID_REQUEST", "请输入有效的 IPv4 或 IPv6 地址", false)
	}
	return address.Unmap(), nil
}

func (options *routingTraceOptions) metadata() (C.Metadata, error) {
	metadata := C.Metadata{DstPort: options.Port, SrcPort: options.SourcePort, InPort: options.InboundPort}
	if metadata.DstPort == 0 {
		metadata.DstPort = 443
	}
	switch strings.ToLower(strings.TrimSpace(options.Network)) {
	case "", "tcp":
		metadata.NetWork = C.TCP
	case "udp":
		metadata.NetWork = C.UDP
	default:
		return metadata, failure("INVALID_REQUEST", "网络协议必须为 TCP 或 UDP", false)
	}
	if inbound := strings.ToUpper(strings.TrimSpace(options.Inbound)); inbound != "" {
		kind, err := C.ParseType(inbound)
		if err != nil {
			return metadata, failure("INVALID_REQUEST", "入站类型无效", false)
		}
		metadata.Type = *kind
	} else {
		metadata.Type = C.HTTPS
	}

	rawHost := strings.TrimSpace(options.Host)
	// 支持直接粘贴完整 URL（如从浏览器复制）：先解析出主机名，再做域名/IP 校验。
	if strings.Contains(rawHost, "://") {
		parsed, err := url.Parse(rawHost)
		if err != nil || parsed.Scheme == "" || parsed.Hostname() == "" {
			return metadata, failure("INVALID_REQUEST", "请输入目标域名或 IP 地址", false)
		}
		rawHost = parsed.Hostname()
	}
	host := strings.TrimSuffix(rawHost, ".")
	if address, err := traceAddress(host); err == nil {
		metadata.DstIP = address
		options.Host = address.String()
	} else {
		// IDNA 同时验证 Internationalized Domain Name 和 ASCII 标签，禁止端口、路径与通配符。
		name, err := idna.Lookup.ToASCII(host)
		if err != nil || name == "" || len(name) > 253 || strings.Contains(name, "..") ||
			strings.HasPrefix(name, ".") || strings.ContainsAny(name, ":/@#?[]\\*") {
			return metadata, failure("INVALID_REQUEST", "请输入目标域名或 IP 地址", false)
		}
		metadata.Host = strings.ToLower(name)
		options.Host = metadata.Host
	}
	if options.DestinationIP != "" {
		address, err := traceAddress(options.DestinationIP)
		if err != nil {
			return metadata, err
		}
		if metadata.Host == "" && address != metadata.DstIP {
			return metadata, failure("INVALID_REQUEST", "目标 IP 与填写的目标地址不一致", false)
		}
		metadata.DstIP = address
	}
	if options.SourceIP != "" {
		address, err := traceAddress(options.SourceIP)
		if err != nil {
			return metadata, err
		}
		metadata.SrcIP = address
	}
	metadata.InName = strings.TrimSpace(options.InboundName)
	metadata.Process = strings.TrimSpace(options.Process)
	metadata.ProcessPath = strings.TrimSpace(options.ProcessPath)
	for _, value := range []string{metadata.InName, metadata.Process, metadata.ProcessPath} {
		if len(value) > 2048 || strings.IndexFunc(value, unicode.IsControl) >= 0 {
			return metadata, failure("INVALID_REQUEST", "入站或进程信息无效", false)
		}
	}
	if metadata.Process == "" && metadata.ProcessPath != "" {
		metadata.Process = metadata.ProcessPath[strings.LastIndexAny(metadata.ProcessPath, "/\\")+1:]
	}
	return metadata, nil
}

func (e *Engine) verifyRoutingTraceLocked(options routingTraceOptions) error {
	if e.dataDir == "" {
		return failure("NOT_INITIALIZED", "内核尚未初始化", false)
	}
	if e.state != "running" || e.current == nil {
		return failure("NOT_RUNNING", "连接后才能追踪实时规则", true)
	}
	if options.Revision == "" || e.revision != options.Revision || e.traffic.profile != options.ProfileID ||
		(options.ExpectedInstanceID != "" && e.instanceID != options.ExpectedInstanceID) {
		return failure("PROFILE_CHANGED", "内核运行配置已变化，请重新读取规则", true)
	}
	return nil
}

// DNS 仅在当前规则要求目标地址且没有显式地址时查询；等待 DNS 时不占用生命周期锁。
// 查询返回后，按同一运行版本重新匹配，既不拨号到目标地址，也不写入真实流量命中统计。
func (e *Engine) traceRouting(payload string) (any, error) {
	var options routingTraceOptions
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	metadata, err := options.metadata()
	if err != nil {
		return nil, err
	}

	// 使用作用域封装锁，规则匹配出错时也由 Invoke 的统一异常处理释放生命周期锁。
	trace := func(resolve bool, generation uint64, address netip.Addr) (routingTraceResult, string, routingTraceLookup, uint64, error) {
		e.mu.Lock()
		defer e.mu.Unlock()
		if err := e.verifyRoutingTraceLocked(options); err != nil {
			return routingTraceResult{}, "", nil, 0, err
		}
		if !resolve && e.generation != generation {
			return routingTraceResult{}, "", nil, 0, failure("PROFILE_CHANGED", "内核运行配置已变化，请重新读取规则", true)
		}
		if address.IsValid() {
			metadata.DstIP = address
		}
		result, host, err := e.matchRoutingTraceLocked(options, metadata, resolve)
		var lookup routingTraceLookup
		if host != "" {
			lookup = currentRoutingTraceLookup()
		}
		return result, host, lookup, e.generation, err
	}
	result, host, dns, generation, err := trace(true, 0, netip.Addr{})
	if err != nil {
		return nil, err
	}
	if host == "" {
		return result, nil
	}

	ctx, cancel := context.WithTimeout(context.Background(), resolver.DefaultDNSTimeout)
	defer cancel()
	address, dnsErr := lookupRoutingTraceIP(ctx, dns, host)
	result, _, _, _, err = trace(false, generation, address)
	if err != nil {
		return nil, err
	}
	result.DNSAttempted = true
	if dnsErr != nil && result.Mode == "rule" {
		result.DNSError = "目标域名解析失败，已按未取得目标 IP 的情况匹配"
	}
	return result, nil
}

// 仿照内核 ResolveIP 的服务选择和 IPv4 优先行为。解析器和 IPv6 开关在锁内取值，
// 防止释放锁后旧请求误用下一份配置的解析设置。静态 hosts 已在规则匹配前处理。
func currentRoutingTraceLookup() routingTraceLookup {
	dns := resolver.NodexDNS().DefaultResolver
	if dns == nil || !dns.Invalid() {
		dns = resolver.SystemResolver
	}
	if dns == nil {
		return nil
	}
	if resolver.DisableIPv6.Load() {
		return dns.LookupIPv4
	}
	return dns.LookupIP
}

func lookupRoutingTraceIP(ctx context.Context, dns routingTraceLookup, host string) (netip.Addr, error) {
	if dns == nil {
		return netip.Addr{}, resolver.ErrIPNotFound
	}
	addresses, err := dns(ctx, host)
	if err != nil {
		return netip.Addr{}, err
	}
	ipv4, ipv6 := resolver.SortationAddr(addresses)
	if len(ipv4) > 0 {
		return ipv4[rand.IntN(len(ipv4))], nil
	}
	if len(ipv6) > 0 {
		return ipv6[rand.IntN(len(ipv6))], nil
	}
	return netip.Addr{}, resolver.ErrIPNotFound
}

func (e *Engine) matchRoutingTraceLocked(options routingTraceOptions, metadata C.Metadata, resolve bool) (routingTraceResult, string, error) {
	result := routingTraceResult{
		Mode: tunnel.Mode().String(), Revision: e.revision, ProfileID: e.traffic.profile, InstanceID: e.instanceID, Host: options.Host,
		Port: metadata.DstPort, Network: metadata.NetWork.String(), Steps: []routingTraceStep{}, Chain: []string{},
	}
	proxies := e.current.Proxies
	if options.DestinationIP == "" {
		if metadata.Host == "" && metadata.DstIP.IsValid() && resolver.MappingEnabled() {
			if host, ok := resolver.FindHostByIP(metadata.DstIP); ok {
				metadata.Host = host
				if resolver.IsFakeIP(metadata.DstIP) {
					metadata.DstIP = netip.Addr{}
				}
			} else if resolver.IsFakeIP(metadata.DstIP) {
				return result, "", failure("TRACE_FAKE_IP", "该模拟地址没有对应的域名，请输入原始域名", false)
			}
		} else if node, ok := resolver.NodexDNS().DefaultHosts.Search(metadata.Host, true); ok {
			metadata.Host = node.Domain
		}
		if metadata.Host != "" && !metadata.DstIP.IsValid() {
			if node, ok := resolver.NodexDNS().DefaultHosts.Search(metadata.Host, false); ok {
				metadata.DstIP, _ = node.RandIP()
			}
		}
	}
	if result.Mode == "direct" || result.Mode == "global" {
		result.useProxyPath(traceProxyPath(proxies[strings.ToUpper(result.Mode)], &metadata), &metadata)
		return result, "", nil
	}
	resolveHost := ""
	helper := C.RuleMatchHelper{CheckPassRule: func(name string) bool {
		return traceProxyHasType(proxies[name], &metadata, C.PassRule)
	}}
	if resolve {
		helper.ResolveIP = func() {
			if !metadata.Resolved() {
				resolveHost = metadata.Host
			}
		}
	}

	// Mihomo 顶层规则包装器会修改命中与未命中统计。读取其禁用状态，再使用
	// 包装器中的原生规则匹配器，使规则集、逻辑规则、子规则保持真实匹配语义。
	mainRules, subRules := e.current.Rules, e.current.SubRules
	rematched := make(map[string]bool)
	for {
		activeRules, scope := mainRules, ""
		if rules, ok := subRules[metadata.SpecialRules]; ok {
			activeRules, scope = rules, metadata.SpecialRules
		}
		var rematch C.Proxy
		var rematchRule C.Rule
		var rematchIndex int
	matchRules:
		for index, rule := range activeRules {
			matcher := rule
			if wrapped, ok := rule.(C.RuleWrapper); ok {
				if wrapped.IsDisabled() {
					result.record(index, scope, rule, "", "disabled")
					continue
				}
				matcher = wrapped.Unwrap()
			}
			matched, name := matcher.Match(&metadata, helper)
			if resolveHost != "" {
				return result, resolveHost, nil
			}
			if !matched {
				result.record(index, scope, rule, "", "miss")
				continue
			}
			proxy := proxies[name]
			if proxy == nil {
				result.record(index, scope, rule, name, "unavailable")
				continue
			}
			path := traceProxyPath(proxy, &metadata)
			for _, candidate := range path {
				switch candidate.Type() {
				case C.Pass:
					result.record(index, scope, rule, name, "pass")
					continue matchRules
				case C.Rematch:
					result.record(index, scope, rule, name, "rematch")
					rematch, rematchRule, rematchIndex = candidate, rule, index
					break matchRules
				}
			}
			if metadata.NetWork == C.UDP && !proxy.SupportUDP() {
				result.record(index, scope, rule, name, "udp-unsupported")
				// 追踪绕过统计包装器，但必须与实际转发对本地域名规则的处理一致。
				if local, ok := rule.(*localDomainRule); ok && local.rejectUnsupportedUDP(&metadata) {
					result.finish(traceProxyPath(proxies["REJECT"], &metadata), traceRule(index, scope, rule, name), &metadata)
					return result, "", nil
				}
				continue
			}
			result.finish(path, traceRule(index, scope, rule, name), &metadata)
			return result, "", nil
		}
		if rematch == nil {
			result.useProxyPath(traceProxyPath(proxies["DIRECT"], &metadata), &metadata)
			return result, "", nil
		}
		if rematched[rematch.Name()] {
			match := traceRule(rematchIndex, scope, rematchRule, rematch.Name())
			result.MatchedRule = &match
			result.useProxyPath([]C.Proxy{rematch}, &metadata)
			return result, "", nil
		}
		if err := applyTraceRematch(e.activeConfig, rematch, &metadata); err != nil {
			return result, "", err
		}
		rematched[rematch.Name()] = true
	}
}

func applyTraceRematch(configuration []byte, proxy C.Proxy, metadata *C.Metadata) error {
	// Mihomo 的自动释放包装器不公开 Rematch 的字段。使用同一运行配置中的
	// 元数据动作，避免调用包含套接字操作的代理拨号接口。
	var active struct {
		Proxies []struct {
			Name              string  `yaml:"name"`
			Type              string  `yaml:"type"`
			TargetRematchName *string `yaml:"target-rematch-name"`
			TargetSubRule     *string `yaml:"target-sub-rule"`
			Smux              struct {
				Enabled bool `yaml:"enabled"`
			} `yaml:"smux"`
		} `yaml:"proxies"`
	}
	if proxy.ProxyInfo().ProviderName == "" && yaml.Unmarshal(configuration, &active) == nil {
		for _, candidate := range active.Proxies {
			if candidate.Name != proxy.Name() || candidate.Type != "rematch" || candidate.Smux.Enabled {
				continue
			}
			if candidate.TargetRematchName != nil {
				metadata.RematchName = *candidate.TargetRematchName
			}
			if candidate.TargetSubRule != nil {
				metadata.SpecialRules = *candidate.TargetSubRule
			}
			return nil
		}
	}
	return failure("TRACE_UNAVAILABLE", "运行配置未公开这个重匹配策略的目标，无法追踪后续规则", false)
}

func traceProxyPath(proxy C.Proxy, metadata *C.Metadata) []C.Proxy {
	var path []C.Proxy
	for depth := 0; proxy != nil && depth < 128; depth++ {
		path = append(path, proxy)
		proxy = proxy.Unwrap(metadata, false)
	}
	return path
}

func traceProxyHasType(proxy C.Proxy, metadata *C.Metadata, kind C.AdapterType) bool {
	for depth := 0; proxy != nil && depth < 128; depth++ {
		if proxy.Type() == kind {
			return true
		}
		proxy = proxy.Unwrap(metadata, false)
	}
	return false
}

func traceRule(index int, scope string, rule C.Rule, adapter string) routingTraceRule {
	if adapter == "" {
		adapter = rule.Adapter()
	}
	return routingTraceRule{Index: index, Type: rule.RuleType().String(), Payload: rule.Payload(), Adapter: adapter, SubRule: scope}
}

func (result *routingTraceResult) record(index int, scope string, rule C.Rule, adapter, status string) {
	if len(result.Steps) >= maxRoutingTraceSteps {
		result.OmittedSteps++
		return
	}
	result.Steps = append(result.Steps, routingTraceStep{routingTraceRule: traceRule(index, scope, rule, adapter), Status: status})
}

func (result *routingTraceResult) finish(path []C.Proxy, matched routingTraceRule, metadata *C.Metadata) {
	result.MatchedRule = &matched
	if len(result.Steps) < maxRoutingTraceSteps {
		result.Steps = append(result.Steps, routingTraceStep{routingTraceRule: matched, Status: "matched"})
	} else {
		result.OmittedSteps++
	}
	result.useProxyPath(path, metadata)
}

func (result *routingTraceResult) useProxyPath(path []C.Proxy, metadata *C.Metadata) {
	if metadata.DstIP.IsValid() {
		result.ResolvedIP = metadata.DstIP.String()
	}
	if len(path) > 0 {
		result.Outbound = path[0].Name()
	}
	for _, proxy := range path {
		result.Chain = append(result.Chain, proxy.Name())
	}
}
