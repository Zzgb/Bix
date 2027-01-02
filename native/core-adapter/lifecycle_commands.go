package coreadapter

import (
	"encoding/json"
	"runtime"
)

// 校验和启动复用同一组订阅参数。仅校验命令允许预览尚未写入本地的备份设置。
func (e *Engine) validateCommandLocked(payload string) (any, error) {
	var options struct {
		StartOptions
		ValidationSettings json.RawMessage `json:"validationSettings"`
	}
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	settings := e.settings
	if len(options.ValidationSettings) > 0 {
		// 导入预检使用备份中的待应用偏好，不写本地文件或替换当前运行配置。
		candidate, err := decodeCompleteSettings(`{"settings":`+string(options.ValidationSettings)+`}`, e.settings)
		if err != nil {
			return nil, err
		}
		settings = candidate
	}
	settings, err := settingsWithProfile(settings, options.CustomOverride)
	if err != nil {
		return nil, err
	}
	result, err := e.validateProfileLocked(options.Config, options.Mode, settings, options.IncludeConfig, options.RenderOnly)
	if err == nil {
		result.ValidationSettingsApplied = len(options.ValidationSettings) > 0
	}
	return result, err
}

// 用户主动启动成功后，不再需要桌面退出时暂存的网络状态。
// 内部重连和失败回退直接调用 startLocked，不经过此处。
func (e *Engine) startCommandLocked(payload string) (any, error) {
	var options StartOptions
	if err := decodePayload(payload, &options); err != nil {
		return nil, err
	}
	result, err := e.startLocked(options)
	if err == nil {
		e.desktopExitState = nil
	}
	return result, err
}

func (e *Engine) stopCommandLocked() (any, error) {
	// Android 的 VPN 可能已被系统撤销。手动停止、系统收回和启动失败
	// 共用同一个入口，先终止转发，再等仍持有 Provider 的资源任务退出。
	if runtime.GOOS == "android" {
		if err := e.stopMobileSessionLocked(); err != nil {
			return nil, err
		}
		return e.snapshotLocked(), nil
	}
	if err := e.stopLocked(); err != nil {
		return nil, err
	}
	e.desktopExitState = nil
	return e.snapshotLocked(), nil
}

// 系统代理和 TUN 可以独立切换。只有改变局域网监听范围才需要重启本地监听。
func (e *Engine) networkSwitchLocked(method, payload string) (any, error) {
	enabled, err := decodeEnabled(payload)
	if err != nil {
		return nil, err
	}
	switch method {
	case "core.systemProxy":
		if enabled && e.systemProxyPortLocked() == 0 {
			return nil, failure("SYSTEM_PROXY_PORT_DISABLED", "Mixed 与 HTTP 端口均已禁用，不能开启系统代理", false)
		}
		if enabled && e.state != "running" {
			return nil, failure("NOT_RUNNING", "请先连接，再开启系统代理", false)
		}
		if err := e.configureSystemProxyLocked(enabled); err != nil {
			return nil, err
		}
		e.systemProxy = enabled
		e.desktopExitState = nil
	case "core.tun":
		if err := e.setTunLocked(enabled); err != nil {
			// 已连接后单独开启网卡也要保留驱动诊断。首次申请系统权限属于正常流程。
			if problem, ok := err.(*APIError); ok && problem.Code == "TUN_START_FAILED" {
				e.appendLog("warning", problem.Message)
			}
			return nil, err
		}
		e.desktopExitState = nil
	case "core.lan":
		if enabled != e.allowLAN && e.state == "running" {
			return e.restartCurrentLocked(enabled)
		}
		e.allowLAN = enabled
	}
	return e.snapshotLocked(), nil
}
