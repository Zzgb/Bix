package coreadapter

import (
	"encoding/json"
	"reflect"
)

// 应用偏好是唯一输入，不接受执行状态或私有文件字段。完整同步需要显式携带
// portsConfigured，不能把默认端口回放误当成用户手动选择。
var completeSettingsKeys = map[string]bool{
	"ports": true, "portsConfigured": true, "subscriptionUserAgent": true,
	"testUrl": true, "testTimeout": true, "logLevel": true,
	"ipv6": true, "tcpConcurrent": true, "unifiedDelay": true,
	"findProcessMode": true, "dns": true, "overrides": true,
	"tun": true,
}

func decodeCompleteSettings(payload string, previous CoreSettings) (CoreSettings, error) {
	var envelope map[string]json.RawMessage
	if err := decodePayload(payload, &envelope); err != nil {
		return CoreSettings{}, err
	}
	if len(envelope) != 1 || envelope["settings"] == nil {
		return CoreSettings{}, failure("INVALID_SETTINGS", "完整同步只接受 settings 对象", false)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(envelope["settings"], &fields); err != nil || fields == nil {
		return CoreSettings{}, failure("INVALID_SETTINGS", "settings 必须为完整的应用偏好对象", false)
	}
	if len(fields) != len(completeSettingsKeys) && len(fields) != len(completeSettingsKeys)-1 {
		return CoreSettings{}, failure("INVALID_SETTINGS", "完整应用偏好字段缺失或包含额外状态", false)
	}
	for key := range completeSettingsKeys {
		if key != "tun" && fields[key] == nil {
			return CoreSettings{}, failure("INVALID_SETTINGS", "完整应用偏好缺少字段："+key, false)
		}
	}
	for key, value := range fields {
		if !completeSettingsKeys[key] {
			return CoreSettings{}, failure("INVALID_SETTINGS", "完整同步不接受字段："+key, false)
		}
		switch key {
		case "ipv6", "tcpConcurrent", "unifiedDelay", "findProcessMode", "dns", "overrides", "tun":
			// 这些字段的 null 明确表示取消覆写，其余类型仍由结构及语义校验检查。
		default:
			if string(value) == "null" {
				return CoreSettings{}, failure("INVALID_SETTINGS", key+" 不能为空", false)
			}
		}
	}
	var ports map[string]json.RawMessage
	if err := json.Unmarshal(fields["ports"], &ports); err != nil || len(ports) != 5 {
		return CoreSettings{}, failure("INVALID_SETTINGS", "完整同步必须包含全部五项端口", false)
	}
	for key, value := range ports {
		if key != "mixed" && key != "http" && key != "socks" && key != "redir" && key != "tproxy" || string(value) == "null" {
			return CoreSettings{}, failure("INVALID_SETTINGS", "端口字段缺失、为空或不受支持："+key, false)
		}
	}
	// 内部持久标记仅由已验证的公开元数据转换，调用方不能写 _portsConfigured。
	fields["_portsConfigured"] = fields["portsConfigured"]
	delete(fields, "portsConfigured")
	data, _ := json.Marshal(fields)
	var candidate CoreSettings
	if err := json.Unmarshal(data, &candidate); err != nil {
		return CoreSettings{}, failure("INVALID_SETTINGS", "完整应用偏好类型无效："+err.Error(), false)
	}
	// 运行日志写入设置不参与完整同步，沿用引擎中已保存的偏好后再整体校验。
	candidate.LogWrite, candidate.LogWriteLevel, candidate.LogRetention = previous.LogWrite, previous.LogWriteLevel, previous.LogRetention
	return cleanSettingsCandidate(candidate)
}

func cleanSettingsCandidate(candidate CoreSettings) (CoreSettings, error) {
	var err error
	candidate.DNS, err = cleanDNSOverrides(candidate.DNS)
	if err != nil {
		return CoreSettings{}, err
	}
	candidate.Overrides, err = cleanCoreOverrides(candidate.Overrides)
	if err != nil {
		return CoreSettings{}, err
	}
	candidate.Tun, err = cleanTunSettings(candidate.Tun)
	if err != nil {
		return CoreSettings{}, err
	}
	if err := validateSettings(candidate); err != nil {
		return CoreSettings{}, err
	}
	return candidate, nil
}

// 同步只写入待应用设置，不影响当前订阅、监听、策略组选择、计数和连接。
// 目标订阅的配置在 validate 或 start 时校验。
func (e *Engine) syncSettingsLocked(payload string) (any, error) {
	candidate, err := decodeCompleteSettings(payload, e.settings)
	if err != nil {
		return nil, err
	}
	var envelope struct {
		Settings map[string]json.RawMessage `json:"settings"`
	}
	_ = json.Unmarshal([]byte(payload), &envelope)
	if _, present := envelope.Settings["tun"]; !present {
		// 同步请求未包含 tun 字段时沿用已保存的 TUN 偏好。
		candidate.Tun = e.settings.Tun
	}
	if !reflect.DeepEqual(candidate, e.settings) {
		data, err := json.Marshal(candidate)
		if err != nil {
			return nil, failure("INVALID_SETTINGS", "无法编码完整应用偏好", false)
		}
		// 写入失败时内存偏好和已应用状态都保持原样，调用方可保留本地主源重试。
		if err := writeSettings(e.dataDir, data); err != nil {
			return nil, err
		}
		e.settings = candidate
		e.previewConfig.invalidateBatches()
	}
	return map[string]any{"settings": e.settingsViewLocked(), "requiresReconnect": e.settingsReconnectLocked(), "validationLevel": "structure", "instanceId": e.instanceID}, nil
}
