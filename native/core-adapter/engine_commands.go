package coreadapter

import (
	"fmt"

	"nodex/core-adapter/updater"
)

// 移动端桥接和桌面宿主共用默认引擎及相同的 JSON 响应格式。
func Init(dataDir string) string {
	initializeCoreStorageFromEnvironment()
	migrateLegacyCoreStateFiles(dataDir)
	return encodeReply(map[string]bool{"initialized": true}, defaultEngine.Initialize(dataDir))
}

func Invoke(method, payload string) string { return defaultEngine.Invoke(method, payload) }
func DefaultEngine() *Engine               { return defaultEngine }

// Invoke 统一处理宿主调用中的异常。更新模块已生成完整的响应，直接透传，避免重复编码。
func (e *Engine) Invoke(method, payload string) (response string) {
	defer func() {
		if recovered := recover(); recovered != nil {
			response = encodeReply(nil, failure("CORE_PANIC", "内核调用异常，现有连接状态请重新查询", true))
			e.appendLog("error", fmt.Sprintf("%s 调用出现异常", method))
		}
	}()
	switch method {
	case "updates.progress":
		return updater.Progress(payload)
	case "updates.check", "updates.download", "updates.prepareInstall":
		e.mu.Lock()
		dataDir := e.dataDir
		e.mu.Unlock()
		if dataDir == "" {
			return encodeReply(nil, failure("NOT_INITIALIZED", "内核尚未初始化", false))
		}
		return updater.Handle(method, payload, dataDir, e.updateDownloadRoute)
	}
	data, err := e.invoke(method, payload)
	return encodeReply(data, err)
}

// 脚本、网络请求和资源读取可能耗时，相关处理器只在需要时自行获取锁。
// 调用前持有 e.mu 会阻塞快照请求，并可能导致重复加锁。
func (e *Engine) invoke(method, payload string) (any, error) {
	switch method {
	case "core.rules.scriptSyntax":
		return checkRoutingScriptSyntax(payload)
	case "core.rules.script":
		return runRoutingScript(payload)
	case "core.rules.trace":
		return e.traceRouting(payload)
	case "core.previewDelay":
		return e.previewDelay(payload)
	case "core.nodeDiagnosis":
		return e.nodeDiagnosis(payload)
	case "core.diagnosisProgress":
		return e.diagnosisProgress(payload)
	case "core.subscriptionDownload":
		return e.subscriptionDownload(payload)
	case "core.egress":
		return e.egress(payload)
	case "core.services":
		return e.services(payload)
	case "core.delay":
		return e.delay(payload)
	case "diagnostics.get":
		return e.diagnostics()
	case "dns.query":
		return e.queryDNS(payload)
	case "resources.update":
		return e.updateResource(payload)
	case "resources.prepareRule":
		return e.prepareRemoteRule(payload)
	case "resources.ruleStatus":
		return e.remoteRuleStatus(payload)
	case "resources.ruleContents":
		return e.readRemoteRuleContents(payload)
	}

	e.mu.Lock()
	defer e.mu.Unlock()
	return e.invokeLocked(method, payload)
}

// 状态相关命令在同一个临界区内检查运行条件并提交变更。
func (e *Engine) invokeLocked(method, payload string) (any, error) {
	switch method {
	case "core.start", "core.stop", "core.select", "core.mode", "core.tun", "core.lan", "core.systemProxy", "core.closeConnection":
		// 等待期间会暂时释放锁，必须在随后重新检查退出状态及配置身份。
		e.waitForRetirementLocked()
	}
	if e.dataDir == "" {
		return nil, failure("NOT_INITIALIZED", "内核尚未初始化", false)
	}
	if e.desktopExited && method != "core.desktopExit" {
		return nil, failure("DESKTOP_EXITING", "桌面内核已经退出", false)
	}
	switch method {
	case "startup.get":
		return startupGet()
	case "startup.set":
		enabled, err := decodeEnabled(payload)
		if err != nil {
			return nil, err
		}
		return startupSet(enabled)
	case "settings.get":
		return e.settingsViewLocked(), nil
	case "settings.set":
		return e.setSettingsLocked(payload)
	case "settings.sync":
		return e.syncSettingsLocked(payload)
	case "traffic.get", "traffic.clear", "traffic.retention":
		return e.trafficCommandLocked(method, payload)
	case "traffic.timezone":
		return e.setTrafficTimeZoneLocked(payload)
	case "mitm.get", "mitm.configure", "mitm.certificate", "mitm.set", "mitm.records", "mitm.clear":
		return e.mitmCommandLocked(method, payload)
	case "mitm.key.setup":
		return e.setupMitmKeyLocked(payload)
	case "resources.list":
		return e.resourcesLocked(), nil
	case "dns.networkChanged":
		select {
		case e.networkDNS.events <- struct{}{}:
		default:
		}
		return nil, nil
	case "dns.records", "dns.clear":
		category, err := dnsFilter(payload)
		if err != nil {
			return nil, err
		}
		if method == "dns.records" {
			return e.filteredDNSRecords(category), nil
		}
		removed := e.clearDNSRecords(category)
		return map[string]any{"cleared": true, "removed": removed, "category": category}, nil
	case "core.snapshot":
		var options snapshotOptions
		if err := decodePayload(payload, &options); err != nil {
			return nil, err
		}
		return e.snapshotWithOptionsLocked(options), nil
	case "core.tunRoutes":
		return e.systemTunRoutesLocked(payload)
	case "core.widgetSnapshot":
		return e.widgetSnapshotLocked(payload)
	case "core.desktopResume":
		return e.desktopResumeLocked()
	case "core.desktopExit":
		return map[string]bool{"stopped": true}, e.shutdownDesktopLocked()
	case "core.validate":
		return e.validateCommandLocked(payload)
	case "core.start":
		return e.startCommandLocked(payload)
	case "core.stop":
		return e.stopCommandLocked()
	case "core.select":
		return e.selectProxyLocked(payload)
	case "core.mode":
		return e.routeModeCommandLocked(payload)
	case "core.systemProxy", "core.tun", "core.lan":
		return e.networkSwitchLocked(method, payload)
	case "logs.get":
		return e.readLogs(payload)
	case "logs.clear":
		return e.clearLogs()
	case "logs.configure":
		return e.configureLoggingLocked(payload)
	case "logs.append":
		return e.appendAppLog(payload)
	case "core.connectionPage":
		return e.connectionPageLocked(payload)
	case "core.rules.get", "core.rules.set":
		return e.routingRulesLocked(method, payload)
	case "core.closeConnection":
		return e.closeConnectionLocked(payload)
	case "records.get":
		return e.recordsCommandLocked(payload)
	default:
		return nil, failure("UNKNOWN_METHOD", "不支持的内核方法："+method, false)
	}
}

// 开关参数必须显式指定。区分 false 与缺失字段，避免将无效请求当成关闭操作。
func decodeEnabled(payload string) (bool, error) {
	var options struct {
		Enabled *bool `json:"enabled"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return false, err
	}
	if options.Enabled == nil {
		return false, failure("INVALID_REQUEST", "缺少 enabled", false)
	}
	return *options.Enabled, nil
}

func (e *Engine) recordsCommandLocked(payload string) (any, error) {
	var options struct {
		Kind string `json:"kind"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	switch options.Kind {
	case "dns":
		return e.dnsRecordsCopy(), nil
	case "requests":
		return e.recentRequests.records(), nil
	case "", "connections":
		return e.connectionRecords(nil), nil
	default:
		return nil, failure("UNSUPPORTED_CAPABILITY", "不支持此记录类型", false)
	}
}
