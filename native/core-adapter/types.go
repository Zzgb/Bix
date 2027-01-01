package coreadapter

import "encoding/json"

// 版本及提交与 go.mod 锁定的官方发行标签一致，供各端“关于”页与诊断使用。
const mihomoRelease = "v1.19.35"
const CoreCommit = "af0c8cd6fe314e01cad8bb6bfbe3df717262a1a0"
const CoreVersion = "Mihomo " + mihomoRelease
const MaxConfigBytes = 10 << 20

type APIError struct {
	Code      string `json:"code"`
	Message   string `json:"message"`
	Retryable bool   `json:"retryable"`
}

func (e *APIError) Error() string { return e.Message }

type Reply struct {
	OK    bool      `json:"ok"`
	Data  any       `json:"data,omitempty"`
	Error *APIError `json:"error,omitempty"`
}

func failure(code, message string, retryable bool) *APIError {
	return &APIError{Code: code, Message: message, Retryable: retryable}
}

func encodeReply(data any, err error) string {
	reply := Reply{OK: err == nil, Data: data}
	if err != nil {
		reply.Data = nil
		if api, ok := err.(*APIError); ok {
			reply.Error = api
		} else {
			reply.Error = failure("CORE_ERROR", err.Error(), false)
		}
	}
	buf, marshalErr := json.Marshal(reply)
	if marshalErr != nil {
		return `{"ok":false,"error":{"code":"ENCODING_ERROR","message":"无法编码内核响应","retryable":false}}`
	}
	return string(buf)
}

type ProxyNode struct {
	Name           string  `json:"name"`
	Type           string  `json:"type"`
	ProviderName   string  `json:"providerName,omitempty"`
	DialerProxy    string  `json:"dialerProxy,omitempty"`
	DialerProtocol string  `json:"dialerProtocol,omitempty"`
	Delay          *uint16 `json:"delay,omitempty"`
	DelayStatus    string  `json:"delayStatus,omitempty"`
	Selected       bool    `json:"selected,omitempty"`
	Group          string  `json:"group,omitempty"`
	History        any     `json:"history,omitempty"`
}

type ProxyGroup struct {
	Source     string             `json:"source"`
	Name       string             `json:"name"`
	Type       string             `json:"type"`
	Now        string             `json:"now"`
	Fixed      *string            `json:"fixed,omitempty"`
	All        []string           `json:"all"`
	Members    []ProxyGroupMember `json:"members"`
	Selectable bool               `json:"selectable"`
}

type ProxyGroupMember struct {
	Name string `json:"name"`
	Type string `json:"type"`
	Kind string `json:"kind"`
}

type ConnectionRecord struct {
	ID                 string `json:"id"`
	Source             string `json:"source"`
	Process            string `json:"process,omitempty"`
	Destination        string `json:"destination"`
	DestinationHost    string `json:"destinationHost,omitempty"`
	DestinationAddress string `json:"destinationAddress,omitempty"`
	Network            string `json:"network"`
	Inbound            string `json:"inbound,omitempty"`
	Rule               string `json:"rule"`
	Chain              string `json:"chain"`
	Outbound           string `json:"outbound,omitempty"`
	Upload             int64  `json:"upload"`
	Download           int64  `json:"download"`
	StartedAt          string `json:"startedAt"`
}

// 首页快照只附带记录数量；请求与 DNS 的明细在对应标签打开时再取。
type RecordCounts struct {
	Connections int `json:"connections"`
	TCP         int `json:"tcp"`
	UDP         int `json:"udp"`
	Requests    int `json:"requests"`
	DNS         int `json:"dns"`
}

type Snapshot struct {
	TopologyVersion   string `json:"topologyVersion,omitempty"`
	TopologyUnchanged bool   `json:"topologyUnchanged,omitempty"`

	CoreVersion   string             `json:"coreVersion"`
	CoreCommit    string             `json:"coreCommit"`
	DNSListen     string             `json:"dnsListen,omitempty"`
	PortFallback  *PortFallback      `json:"portFallback,omitempty"`
	Ports         PortSettings       `json:"ports"`
	InstanceID    string             `json:"instanceId"`
	State         string             `json:"state"`
	Generation    uint64             `json:"generation"`
	ProfileID     string             `json:"profileId,omitempty"`
	Revision      string             `json:"revision,omitempty"`
	Mode          string             `json:"mode"`
	StartedAt     string             `json:"startedAt,omitempty"`
	SystemProxy   bool               `json:"systemProxy"`
	Tun           bool               `json:"tun"`
	AllowLAN      bool               `json:"allowLan"`
	Port          int                `json:"port"`
	LocalIP       string             `json:"localIp,omitempty"`
	Up            int64              `json:"up"`
	Down          int64              `json:"down"`
	UploadTotal   int64              `json:"uploadTotal"`
	DownloadTotal int64              `json:"downloadTotal"`
	UpPeak        int64              `json:"upPeak"`
	DownPeak      int64              `json:"downPeak"`
	Memory        uint64             `json:"memory"`
	MemorySource  string             `json:"memorySource"`
	SampledAt     string             `json:"sampledAt"`
	Groups        []ProxyGroup       `json:"groups"`
	Nodes         []ProxyNode        `json:"nodes"`
	Connections   []ConnectionRecord `json:"connections"`
	RecordCounts  RecordCounts       `json:"recordCounts"`
	Capabilities  map[string]bool    `json:"capabilities"`
	LastError     string             `json:"lastError,omitempty"`
}

type PortFallback struct {
	Requested int `json:"requested"`
	Actual    int `json:"actual"`
}

type LogRecord struct {
	ID      uint64 `json:"id,omitempty"`
	Time    string `json:"time"`
	Level   string `json:"level"`
	Message string `json:"message"`
}

type StartOptions struct {
	ProfileID           string            `json:"profileId,omitempty"`
	CustomOverride      string            `json:"customOverride,omitempty"`
	IncludeConfig       bool              `json:"includeConfig,omitempty"`
	RenderOnly          bool              `json:"renderOnly,omitempty"`
	Config              string            `json:"config"`
	Revision            string            `json:"revision"`
	Mode                string            `json:"mode,omitempty"`
	Tun                 *bool             `json:"tun,omitempty"`
	ConfirmReconnect    bool              `json:"confirmReconnect,omitempty"`
	SyntheticGlobal     bool              `json:"syntheticGlobal,omitempty"`
	SwitchProfile       bool              `json:"switchProfile,omitempty"`
	HotReloadOnly       bool              `json:"hotReloadOnly,omitempty"`
	Selections          map[string]string `json:"selections,omitempty"`
	RefreshRevision     string            `json:"refreshRevision,omitempty"`
	// RuleHotOnly 标记本次仅替换自定义规则集，日志与订阅热更新区分开。
	RuleHotOnly         bool              `json:"ruleHotOnly,omitempty"`
	Port                *int              `json:"port,omitempty"`
	LocalRuleCount      int               `json:"localRuleCount,omitempty"`
	DisabledRuleIndices []int             `json:"disabledRuleIndices,omitempty"`
	settingsOverride    *CoreSettings
	validatedHandoff    bool
	keepPlatformTun     bool // 仅重建已生效配置时复用同一个系统 TUN
	runtimeSelections   reconnectSelections
}
