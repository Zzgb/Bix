package coreadapter

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"reflect"
	"strings"

	"github.com/metacubex/mihomo/log"
	"go.yaml.in/yaml/v3"
	"nodex/core-adapter/config"
	"nodex/core-adapter/release"
)

// appDefaults 用于创建和恢复内核设置，appLimits 限定可接受的参数范围。
var appDefaults, appLimits = config.Application()

// 可选覆盖为 nil 时沿用订阅；只暴露已实际接入核心的参数，不保存无效开关。
type CoreSettings struct {
	profile               *profileOverlay // 当前订阅的运行副本；不会写入全局设置文件。
	Ports                 PortSettings    `json:"ports"`
	PortsConfigured       bool            `json:"_portsConfigured,omitempty"`
	SubscriptionUserAgent string          `json:"subscriptionUserAgent"`
	TestURL               string          `json:"testUrl"`
	TestTimeout           int             `json:"testTimeout"`
	LogLevel              string          `json:"logLevel"`
	// 运行日志写入设置：总开关、最低写入等级与全局保留条数（30～256 条）。
	LogWrite        bool           `json:"logWrite"`
	LogWriteLevel   string         `json:"logWriteLevel"`
	LogRetention    int            `json:"logRetention"`
	IPv6            *bool          `json:"ipv6"`
	TCPConcurrent   *bool          `json:"tcpConcurrent"`
	UnifiedDelay    *bool          `json:"unifiedDelay"`
	FindProcessMode *string        `json:"findProcessMode"`
	DNS             map[string]any `json:"dns"`
	Overrides       map[string]any `json:"overrides"`
	Tun             map[string]any `json:"tun"`
}

func defaultSettings() CoreSettings {
	// 每个引擎独立持有可写字段，读取旧配置时 JSON 解码器可能直接修改指针指向的值。
	tcpConcurrent, unifiedDelay := appDefaults.TCPConcurrent, appDefaults.UnifiedDelay
	return CoreSettings{
		Ports:                 PortSettings(appDefaults.Ports),
		SubscriptionUserAgent: release.SubscriptionUserAgent(),
		TestURL:               appDefaults.TestURL,
		TestTimeout:           appDefaults.TestTimeoutMS,
		LogLevel:              appDefaults.LogLevel,
		LogWrite:              true,
		LogWriteLevel:         "debug",
		LogRetention:          defaultLogRetention,
		TCPConcurrent:         &tcpConcurrent,
		UnifiedDelay:          &unifiedDelay,
		Overrides:             applicationCoreDefaults(),
	}
}

// 清空这四项时恢复应用默认值，其他覆写为空时继承订阅。
func applicationCoreDefaults() map[string]any {
	values := appDefaults.Overrides
	return map[string]any{
		"etag-support":        values.ETagSupport,
		"geodata-loader":      values.GeoDataLoader,
		"geo-auto-update":     values.GeoAutoUpdate,
		"geo-update-interval": values.GeoUpdateInterval,
	}
}

// 单次测速或诊断可使用短于偏好设置下限的超时，未传时采用已保存的设置。
func (s CoreSettings) testParameters(url string, timeout int) (string, int) {
	if url == "" {
		url = s.TestURL
	}
	if timeout <= 0 {
		timeout = s.TestTimeout
	}
	return url, min(timeout, appLimits.MaxTestTimeoutMS)
}

func settingsLogLevel(value string) log.LogLevel { return log.LogLevelMapping[value] }

// 校验用：区分「缺失或拼错的等级」与合法的内核日志等级。
func mihomoLogLevel(value string) (log.LogLevel, bool) {
	level, ok := log.LogLevelMapping[strings.ToLower(strings.TrimSpace(value))]
	return level, ok
}

func validateTestURL(value string) error {
	u, err := url.Parse(value)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.User != nil || len(value) > appLimits.MaxTestURLLength {
		return failure("INVALID_SETTINGS", "测速地址必须为不含账号密码的 HTTP 或 HTTPS 地址", false)
	}
	return nil
}

func validateSettings(value CoreSettings) error {
	if err := validatePorts(value.Ports); err != nil {
		return err
	}
	if len(value.SubscriptionUserAgent) == 0 || len(value.SubscriptionUserAgent) > appLimits.MaxUserAgentLength || strings.TrimSpace(value.SubscriptionUserAgent) != value.SubscriptionUserAgent {
		return failure("INVALID_SETTINGS", fmt.Sprintf("订阅 User-Agent 必须为 1～%d 字符且不能包含首尾空格", appLimits.MaxUserAgentLength), false)
	}
	for _, r := range value.SubscriptionUserAgent {
		if r < 32 || r == 127 {
			return failure("INVALID_SETTINGS", "订阅 User-Agent 不能包含换行或控制字符", false)
		}
	}
	if err := validateTestURL(value.TestURL); err != nil {
		return err
	}
	if value.TestTimeout < appLimits.MinTestTimeoutMS || value.TestTimeout > appLimits.MaxTestTimeoutMS {
		return failure("INVALID_SETTINGS", fmt.Sprintf("测速超时必须在 %d～%d 毫秒之间", appLimits.MinTestTimeoutMS, appLimits.MaxTestTimeoutMS), false)
	}
	if _, ok := log.LogLevelMapping[value.LogLevel]; !ok {
		return failure("INVALID_SETTINGS", "不支持的日志等级", false)
	}
	if _, ok := log.LogLevelMapping[value.LogWriteLevel]; !ok {
		return failure("INVALID_SETTINGS", "不支持的日志写入等级", false)
	}
	if value.LogRetention < minLogRetention || value.LogRetention > maxLogRetention {
		return failure("INVALID_SETTINGS", fmt.Sprintf("日志保留条数必须在 %d～%d 条之间", minLogRetention, maxLogRetention), false)
	}
	if value.FindProcessMode != nil && *value.FindProcessMode != "off" && *value.FindProcessMode != "strict" && *value.FindProcessMode != "always" {
		return failure("INVALID_SETTINGS", "进程匹配仅支持 off、strict、always 或 null", false)
	}
	if _, err := cleanDNSOverrides(value.DNS); err != nil {
		return err
	}
	_, err := cleanCoreOverrides(value.Overrides)
	if err != nil {
		return err
	}
	_, err = cleanTunSettings(value.Tun)
	return err
}

func loadSettings(dataDir string) (CoreSettings, error) {
	value := defaultSettings()
	data, err := readCoreState(dataDir, "core-settings.json")
	if os.IsNotExist(err) {
		return value, nil
	}
	if err != nil {
		return value, failure("STORAGE_ERROR", "读取核心设置失败："+err.Error(), true)
	}
	if err := json.Unmarshal(data, &value); err != nil {
		return value, failure("INVALID_SETTINGS", "核心设置文件损坏，请修复后重试", false)
	}
	value.SubscriptionUserAgent = release.MigrateUserAgent(value.SubscriptionUserAgent)
	// 旧文件的 null 表示未设置。运行时完整同步中的 null 表示取消覆写。
	if value.TCPConcurrent == nil {
		enabled := appDefaults.TCPConcurrent
		value.TCPConcurrent = &enabled
	}
	if value.UnifiedDelay == nil {
		enabled := appDefaults.UnifiedDelay
		value.UnifiedDelay = &enabled
	}
	if value.Overrides == nil {
		value.Overrides = map[string]any{}
	}
	for key, defaultValue := range applicationCoreDefaults() {
		if old, exists := value.Overrides[key]; !exists || emptyDNSValue(old) {
			value.Overrides[key] = defaultValue
		}
	}
	value.Overrides = stripRetiredOverrides(value.Overrides)
	value.DNS, err = cleanDNSOverrides(value.DNS)
	if err != nil {
		return value, err
	}
	value.Overrides, err = cleanCoreOverrides(value.Overrides)
	if err != nil {
		return value, err
	}
	value.Tun, err = cleanTunSettings(value.Tun)
	if err != nil {
		return value, err
	}
	return value, validateSettings(value)
}

func (e *Engine) normalizeSettings(input, mode string, allowLAN bool, port int, settings CoreSettings) ([]byte, string, error) {
	data, _, err := normalizeConfigForPort(input, mode, allowLAN, port)
	if err != nil {
		return nil, "", err
	}
	var raw map[string]any
	if err = yaml.Unmarshal(data, &raw); err != nil {
		return nil, "", err
	}
	for key, value := range applicationCoreDefaults() {
		raw[key] = value
	}
	overrides, err := cleanCoreOverrides(settings.Overrides)
	if err != nil {
		return nil, "", err
	}
	// 顶层设置项整项替换；不拼接旧 hosts、鉴权列表或嗅探规则。
	for key, value := range overrides {
		raw[key] = value
	}
	raw["log-level"] = settings.LogLevel
	// 订阅下载与 Mihomo provider 的默认 UA 共用常规设置；provider 自己的显式头保持更高优先级。
	raw["global-ua"] = settings.SubscriptionUserAgent
	raw["tun"] = tunSettingsYAML(settings.Tun)
	raw["port"] = settings.Ports.HTTP
	raw["socks-port"] = settings.Ports.Socks
	raw["redir-port"] = settings.Ports.Redir
	raw["tproxy-port"] = settings.Ports.TProxy
	if settings.IPv6 != nil {
		raw["ipv6"] = *settings.IPv6
	}
	if settings.TCPConcurrent != nil {
		raw["tcp-concurrent"] = *settings.TCPConcurrent
	}
	if settings.UnifiedDelay != nil {
		raw["unified-delay"] = *settings.UnifiedDelay
	}
	if settings.FindProcessMode != nil {
		raw["find-process-mode"] = *settings.FindProcessMode
	}
	if settings.DNS != nil {
		dns := raw["dns"].(map[string]any)
		overrides, err := cleanDNSOverrides(settings.DNS)
		if err != nil {
			return nil, "", err
		}
		mergeDNSOverrides(dns, overrides)
	}
	if err := settings.profile.apply(raw); err != nil {
		return nil, "", err
	}
	// 保留 system 及各组策略原文。物理网络变化只更新内核运行时快照，不改变配置哈希。
	// DNS 本地监听是应用默认，与 TUN 53 端口劫持分别管理；订阅不能自行开放端口。
	dns := raw["dns"].(map[string]any)
	dns["listen"] = effectiveDNSListen(settings)
	// 在订阅和用户 DNS 覆写合并后计算，预览、实际网卡和系统恢复使用相同的路由。
	exclusions, err := tunRouteExclusions(dns, raw["ipv6"] != false)
	if err != nil {
		return nil, "", err
	}
	raw["tun"].(map[string]any)["route-exclude-address"] = exclusions
	data, err = yaml.Marshal(raw)
	if err != nil {
		return nil, "", err
	}
	if len(data) > MaxConfigBytes {
		return nil, "", failure("INVALID_CONFIG", "最终配置超过 10MiB 上限", false)
	}
	hash := sha256.Sum256(data)
	return data, hex.EncodeToString(hash[:]), nil
}

func (e *Engine) settingsViewLocked() map[string]any {
	data, _ := json.Marshal(e.settings)
	var result map[string]any
	_ = json.Unmarshal(data, &result)
	result["requiresReconnect"] = e.settingsReconnectLocked()
	delete(result, "_portsConfigured")
	result["portsConfigured"] = e.settings.PortsConfigured
	return result
}

func (e *Engine) settingsReconnectLocked() bool {
	if e.state != "running" {
		return false
	}
	// 以原始订阅重新叠加，取消覆盖(null)也能恢复订阅本身的值。
	settings, err := settingsWithProfile(e.settings, e.appliedSettings.profileText())
	if err != nil {
		return true
	}
	port := e.port
	if settings.PortsConfigured {
		port = settings.Ports.Mixed
	}
	_, hash, err := e.normalizeSettings(e.sourceConfig, e.mode, e.allowLAN, port, settings)
	return err != nil || hash != e.configHash
}

func (e *Engine) setSettingsLocked(payload string) (any, error) {
	var options struct {
		Patch map[string]json.RawMessage `json:"patch"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	if options.Patch == nil {
		return nil, failure("INVALID_SETTINGS", "缺少 patch 对象", false)
	}
	oldJSON, _ := json.Marshal(e.settings)
	var values map[string]json.RawMessage
	_ = json.Unmarshal(oldJSON, &values)
	previousRetention := e.settings.LogRetention
	for key, value := range options.Patch {
		if _, ok := values[key]; !ok || strings.HasPrefix(key, "_") {
			return nil, failure("INVALID_SETTINGS", "不支持的设置项："+key, false)
		}
		if string(value) == "null" && (key == "testUrl" || key == "testTimeout" || key == "logLevel" || key == "logWrite" || key == "logWriteLevel" || key == "logRetention" || key == "ports" || key == "subscriptionUserAgent") {
			return nil, failure("INVALID_SETTINGS", key+" 不能为空", false)
		}
		if key == "ports" {
			var patch map[string]json.RawMessage
			if json.Unmarshal(value, &patch) != nil || patch == nil {
				return nil, failure("INVALID_PORT", "ports 必须为端口对象", false)
			}
			var merged map[string]json.RawMessage
			json.Unmarshal(values["ports"], &merged)
			for name, number := range patch {
				if _, ok := merged[name]; !ok || string(number) == "null" {
					return nil, failure("INVALID_PORT", "不支持或为空的端口字段："+name, false)
				}
				merged[name] = number
			}
			value, _ = json.Marshal(merged)
		}
		values[key] = value
	}
	data, _ := json.Marshal(values)
	var candidate CoreSettings
	if err := json.Unmarshal(data, &candidate); err != nil {
		return nil, failure("INVALID_SETTINGS", "设置项类型错误："+err.Error(), false)
	}
	if _, ok := options.Patch["ports"]; ok {
		candidate.PortsConfigured = true
	}
	candidate, err := cleanSettingsCandidate(candidate)
	if err != nil {
		return nil, err
	}
	validationLevel := "structure"
	// Windows 可复用已有隔离进程；移动端保存只结构预校验，不能在活动单例 Parse。
	effective, err := settingsWithProfile(candidate, e.appliedSettings.profileText())
	if err != nil {
		return nil, err
	}
	if e.sourceConfig != "" {
		port := e.port
		if effective.PortsConfigured {
			port = effective.Ports.Mixed
		}
		if _, _, err := e.normalizeSettings(e.sourceConfig, e.mode, e.allowLAN, port, effective); err != nil {
			return nil, err
		}
	}
	_, dnsChanged := options.Patch["dns"]
	_, overridesChanged := options.Patch["overrides"]
	if (dnsChanged || overridesChanged) && e.validator != nil {
		source := e.sourceConfig
		if source == "" {
			source = "rules: ['MATCH,DIRECT']\n"
		}
		port := e.port
		if effective.PortsConfigured {
			port = effective.Ports.Mixed
		}
		data, _, err := e.normalizeSettings(source, e.mode, e.allowLAN, port, effective)
		if err != nil {
			return nil, err
		}
		if err := e.validator(data); err != nil {
			return nil, err
		}
		validationLevel = "full"
	}
	data, _ = json.Marshal(candidate)
	if !reflect.DeepEqual(candidate, e.settings) {
		if err := writeSettings(e.dataDir, data); err != nil {
			return nil, err
		}
		e.settings = candidate
		e.previewConfig.invalidateBatches()
		e.applyLogSettings(candidate)
		if candidate.LogRetention != previousRetention {
			e.logWriteMu.Lock()
			e.logMu.Lock()
			e.logs.trim(candidate.LogRetention)
			e.logMu.Unlock()
			e.logWriteMu.Unlock()
		}
		level := log.LogLevelMapping[effective.LogLevel]
		e.logMinimum.Store(int32(level))
		// 热修改只调整本机日志过滤，保持内核全局输出级别不变。
		if e.state == "running" {
			e.appliedSettings.LogLevel = effective.LogLevel
			updated, hash, err := e.normalizeSettings(e.sourceConfig, e.mode, e.allowLAN, e.port, e.appliedSettings)
			if err == nil {
				e.activeConfig, e.configHash = updated, hash
			}
		}
	}
	return map[string]any{"settings": e.settingsViewLocked(), "requiresReconnect": e.settingsReconnectLocked(), "validationLevel": validationLevel}, nil
}

func writeSettings(dataDir string, data []byte) error {
	return writeCoreState(dataDir, "core-settings.json", "核心设置", data)
}
