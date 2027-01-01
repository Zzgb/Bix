package coreadapter

import (
	"strconv"

	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/tunnel"
)

type routingRuleHit struct {
	Index    int    `json:"index"`
	Disabled bool   `json:"disabled"`
	Hits     string `json:"hits"`
}

func ruleHit(index int, rule C.RuleWrapper) routingRuleHit {
	return routingRuleHit{Index: index, Disabled: rule.IsDisabled(), Hits: strconv.FormatUint(rule.HitCount(), 10)}
}

// 规则序号仅对同一版本的运行规则有效。命中数和开关从 Mihomo 的原子包装器读取。
func (e *Engine) routingRulesLocked(method, payload string) (any, error) {
	var options struct {
		Revision  string `json:"revision"`
		ProfileID string `json:"profileId"`
		Index     *int   `json:"index,omitempty"`
		Disabled  *bool  `json:"disabled,omitempty"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	if e.state != "running" || e.current == nil {
		return nil, failure("NOT_RUNNING", "连接后才能读取实时规则", true)
	}
	if options.Revision == "" || e.revision != options.Revision || e.traffic.profile != options.ProfileID {
		return nil, failure("PROFILE_CHANGED", "内核运行配置已变化，请重新读取规则", true)
	}
	rules := e.current.Rules
	if method == "core.rules.set" {
		if options.Index == nil || *options.Index < 0 || *options.Index >= len(rules) || options.Disabled == nil {
			return nil, failure("INVALID_REQUEST", "规则序号或开关无效", false)
		}
		rule, ok := rules[*options.Index].(C.RuleWrapper)
		if !ok {
			return nil, failure("UNSUPPORTED_CAPABILITY", "当前规则不支持热更新", false)
		}
		if rule.IsDisabled() != *options.Disabled {
			rule.SetDisabled(*options.Disabled)
			e.resetUDPRoutesLocked()
			e.closeReroutedTCPConnectionsLocked()
		}
		e.egressCache = nil
		return ruleHit(*options.Index, rule), nil
	}
	result := make([]routingRuleHit, len(rules))
	for i, item := range rules {
		rule, ok := item.(C.RuleWrapper)
		if !ok {
			return nil, failure("UNSUPPORTED_CAPABILITY", "当前规则不提供命中数", false)
		}
		result[i] = ruleHit(i, rule)
	}
	return result, nil
}

// UDP 复用源端口，同一应用更新规则后访问另一目的地址也可能命中原 NAT 项。
// 在提交完成后统一切换，清理失败候选或校验时不应打断当前的转发。
func (e *Engine) resetUDPRoutesLocked() {
	e.finishRetirementLocked(nil, tunnel.NodexBeginResetUDP(e.recentRequests.observe))
}

// 先检查全部索引，再对包装器应用开关。通过同一个路径处理启动、热更新和宿主迁移。
func applyDisabledRoutingIndices(rules []C.Rule, indices []int) error {
	if err := validateDisabledRoutingIndices(rules, indices); err != nil {
		return err
	}
	disabled := make(map[int]bool, len(indices))
	for _, i := range indices {
		disabled[i] = true
	}
	for i, item := range rules {
		if rule, ok := item.(C.RuleWrapper); ok && rule.IsDisabled() != disabled[i] {
			rule.SetDisabled(disabled[i])
		}
	}
	return nil
}

func validateDisabledRoutingIndices(rules []C.Rule, indices []int) error {
	for _, index := range indices {
		if index < 0 || index >= len(rules) {
			return failure("INVALID_REQUEST", "关闭的最终规则已不存在", false)
		}
		if _, ok := rules[index].(C.RuleWrapper); !ok {
			return failure("UNSUPPORTED_CAPABILITY", "当前规则不支持开关", false)
		}
	}
	return nil
}

func (e *Engine) disabledRoutingIndicesLocked() []int {
	var indices []int
	if e.current != nil {
		for i, item := range e.current.Rules {
			if rule, ok := item.(C.RuleWrapper); ok && rule.IsDisabled() {
				indices = append(indices, i)
			}
		}
	}
	return indices
}
