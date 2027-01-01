package coreadapter

import (
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel/statistic"
)

// 规则热更新只替换规则表：新连接用新规则，但已建立的 TCP 连接仍沿用建立时选的出口。
// 对已被直连/拒绝或其它策略命中的域名，连接列表会继续显示旧出口，实际流量也仍在走旧路径。
// 这里在规则提交后按新规则重新匹配一次活动连接，只关闭出口确实发生变化的 TCP 连接，
// 让应用重连后按新规则分流；出口未变的连接保持不动。
func (e *Engine) closeReroutedTCPConnectionsLocked() int {
	if e.state != "running" || e.current == nil || e.mode != "rule" {
		return 0
	}
	var stale []statistic.Tracker
	statistic.DefaultManager.Range(func(tracker statistic.Tracker) bool {
		info := tracker.Info()
		if info == nil || info.Metadata == nil || info.Metadata.NetWork != C.TCP {
			return true
		}
		// Chain 的顺序是 [最内层物理节点, ..., 最外层规则命中的策略组/出口]；流量实际经由最外层目标，
		// 因此用最后一项与新规则命中的目标比较。
		if len(info.Chain) == 0 {
			return true
		}
		current := info.Chain[len(info.Chain)-1]
		if current == "" {
			return true
		}
		next, ok := e.matchedOutboundNameLocked(info.Metadata)
		if !ok || next == current {
			return true
		}
		stale = append(stale, tracker)
		return true
	})
	for _, tracker := range stale {
		_ = tracker.Close()
	}
	return len(stale)
}

// matchedOutboundNameLocked 按 mihomo 规则匹配语义（禁用开关、PASS、REMATCH、子规则、策略组嵌套）
// 重新计算一条活动连接现在应命中的顶层出口名；只对能确定结果的情况返回 ok=true，
// 任何无法确定或需要 DNS/进程解析的控制流都保持现状，不贸然断开连接。
func (e *Engine) matchedOutboundNameLocked(meta *C.Metadata) (string, bool) {
	// 在副本上匹配，避免规则匹配（规则集源地址交换、GEOIP 写入等）修改活动连接的共享元数据。
	metadata := *meta
	helper := C.RuleMatchHelper{
		ResolveIP:   func() {},
		FindProcess: func() {},
		CheckPassRule: func(name string) bool {
			return traceProxyHasType(e.current.Proxies[name], &metadata, C.PassRule)
		},
	}
	rematched := make(map[string]bool)
	for pass := 0; pass < 8; pass++ {
		rules := e.current.Rules
		if metadata.SpecialRules != "" {
			if sub, ok := e.current.SubRules[metadata.SpecialRules]; ok {
				rules = sub
			}
		}
		var rematch C.Proxy
	matchRules:
		for _, rule := range rules {
			matcher := rule
			if wrapper, ok := rule.(C.RuleWrapper); ok {
				if wrapper.IsDisabled() {
					continue
				}
				// 解包到原始规则，避免调用会累加 Hit/Miss 计数的规则包装器而污染真实命中统计。
				matcher = unwrapRuleForMatch(wrapper)
			}
			matched, name := matcher.Match(&metadata, helper)
			if !matched || name == "" {
				continue
			}
			proxy := e.current.Proxies[name]
			if proxy == nil {
				// 与 mihomo 一致：目标代理不存在时继续检查后面的规则。
				continue
			}
			for _, candidate := range traceProxyPath(proxy, &metadata) {
				switch candidate.Type() {
				case C.Pass:
					continue matchRules
				case C.Rematch:
					rematch = candidate
					break matchRules
				}
			}
			return name, true
		}
		if rematch == nil {
			// 没有任何规则命中（或匹配结果不确定）：保守处理，不关闭连接。
			return "", false
		}
		if rematched[rematch.Name()] {
			return "", false
		}
		if err := applyTraceRematch(e.activeConfig, rematch, &metadata); err != nil {
			return "", false
		}
		rematched[rematch.Name()] = true
	}
	return "", false
}

// 逐层解开带计数/本地保护包装，只保留规则本身。
func unwrapRuleForMatch(rule C.Rule) C.Rule {
	for depth := 0; depth < 8; depth++ {
		unwrapped, ok := rule.(interface{ Unwrap() C.Rule })
		if !ok {
			break
		}
		next := unwrapped.Unwrap()
		if next == nil || next == rule {
			break
		}
		rule = next
	}
	return rule
}
