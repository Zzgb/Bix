package coreadapter

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/tunnel"
)

const routeModeFile = "route-mode.json"

type routeModePreference struct {
	Mode string `json:"mode"`
}

func readRouteMode(directory string) (string, error) {
	data, err := readCoreState(directory, routeModeFile)
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", failure("STORAGE_ERROR", "读取上次的出站模式失败："+err.Error(), true)
	}
	var saved routeModePreference
	if err := json.Unmarshal(data, &saved); err != nil {
		return "", failure("STORAGE_ERROR", "保存的出站模式无法读取", false)
	}
	if _, err := parseMode(saved.Mode); err != nil {
		return "", failure("STORAGE_ERROR", "保存的出站模式无效", false)
	}
	return saved.Mode, nil
}

// activeConfig 只保存 normalizeSettings 输出的规范 YAML。模式已经由 parseMode
// 白名单验证，仅替换顶层这一行，保留规则、节点或多行文本里缩进的同名字段。
// 遇到不符合规范的旧配置时仍走完整的解析与校验，不能接受部分匹配。
func (e *Engine) configForModeLocked(value string) ([]byte, string, error) {
	before := []byte("\nmode: " + e.mode + "\n")
	prefix, suffix, found := bytes.Cut(e.activeConfig, before)
	if !found || bytes.Contains(suffix, []byte("\nmode: ")) {
		return e.normalizeSettings(e.sourceConfig, value, e.allowLAN, e.port, e.appliedSettings)
	}
	if value == e.mode {
		return e.activeConfig, e.configHash, nil
	}
	length := len(e.activeConfig) + len(value) - len(e.mode)
	if length > MaxConfigBytes {
		return nil, "", failure("INVALID_CONFIG", "最终配置超过 10MiB 上限", false)
	}
	normalized := make([]byte, 0, length)
	normalized = append(normalized, prefix...)
	normalized = append(normalized, "\nmode: "...)
	normalized = append(normalized, value...)
	normalized = append(normalized, '\n')
	normalized = append(normalized, suffix...)
	hash := sha256.Sum256(normalized)
	return normalized, hex.EncodeToString(hash[:]), nil
}

// 命令可能在等待旧连接回收期间跨过一次重连，提交前须核对请求所针对的实例与订阅。
// 未连接时仍允许预选模式，此时没有正在运行的代次可供比较。
func (e *Engine) routeModeCommandLocked(payload string) (any, error) {
	var options struct {
		Mode               string  `json:"mode"`
		Group              string  `json:"group"`
		ExpectedRevision   string  `json:"expectedRevision"`
		ExpectedInstanceID string  `json:"expectedInstanceId"`
		ExpectedProfileID  string  `json:"expectedProfileId"`
		ExpectedGeneration *uint64 `json:"expectedGeneration"`
		ExpectStopped      bool    `json:"expectStopped"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	if options.ExpectStopped && e.state != "stopped" && e.state != "error" ||
		options.ExpectedRevision != "" && options.ExpectedRevision != e.revision ||
		options.ExpectedInstanceID != "" && (e.state != "running" || options.ExpectedInstanceID != e.instanceID) ||
		options.ExpectedGeneration != nil && e.state == "running" && *options.ExpectedGeneration != e.generation ||
		options.ExpectedProfileID != "" && e.traffic.profile != "" && options.ExpectedProfileID != e.traffic.profile {
		return nil, failure("PROFILE_CHANGED", "运行配置已改变，未修改出站模式", true)
	}
	if err := e.setRouteModeLocked(options.Mode, options.Group); err != nil {
		return nil, err
	}
	return e.snapshotLocked(), nil
}

// 模式和全局出口在同一条命令中提交。先验证依赖和权限，持久化失败时不碰原选择。
func (e *Engine) setRouteModeLocked(value, group string) error {
	mode, err := parseMode(value)
	if err != nil {
		return err
	}
	var normalized []byte
	var hash string
	if e.current != nil {
		normalized, hash, err = e.configForModeLocked(value)
		if err != nil {
			return err
		}
	}
	var selector *outboundgroup.Selector
	var retire groupRetirer
	if group != "" && (mode != tunnel.Global || e.state != "running") {
		return failure("INVALID_GLOBAL_GROUP", "仅已连接的全局模式可以指定出口分组", false)
	}
	if e.current != nil && mode == tunnel.Global {
		proxies := allProxies()
		global := proxies["GLOBAL"]
		if global != nil {
			selector, _ = global.Adapter().(*outboundgroup.Selector)
			retire, _ = global.(groupRetirer)
		}
		if group != "" {
			target := proxies[group]
			if selector == nil || target == nil || !isGroup(target.Type()) || !hasGroupMember(global, group) {
				return failure("INVALID_GLOBAL_GROUP", "当前全局策略组不包含这个订阅分组", false)
			}
			if err := validateGlobalSelectionWithProxies(proxies, group); err != nil {
				return err
			}
		} else if selector != nil && builtInGlobal(global) && !hasGroupMember(global, selector.NodexSelected()) {
			// 小组件和停核预选没有页面分组，沿用有效手选（包括显式 DIRECT），仅补缺省出口。
			group = defaultGlobalMember(proxies)
		}
	}
	// 切换时就落盘，覆盖移动端被系统回收等无法收到退出回调的情况。
	// 保存失败时不切换内核或界面显示的模式，用户可直接重试。
	data, _ := json.Marshal(routeModePreference{Mode: value})
	if err := writeCoreState(e.dataDir, routeModeFile, "出站模式", data); err != nil {
		return err
	}
	var finishGroup, finishMode func()
	if e.current != nil {
		if group != "" && selector != nil {
			changed := selector.Now() != group
			selector.ForceSet(group)
			if changed && retire != nil {
				finishGroup = retire.NodexBeginRetireGroupConnections(group)
			}
		}
		e.current.General.Mode = mode
		// 已建立的 TCP 连接和 UDP 映射不能迁移到另一出口。结束使用旧模式的
		// 业务连接，使应用原地重新连接，同时保留监听端口、开关和流量计数。
		finishMode = tunnel.NodexBeginSwitchMode(mode, e.recentRequests.observe)
		e.activeConfig, e.configHash = normalized, hash
	}
	e.mode = value
	e.finishRetirementLocked(finishGroup, finishMode)
	return nil
}
