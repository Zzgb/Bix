package coreadapter

import (
	"encoding/json"
	"errors"
	"os"
)

const desktopNetworkFile = "desktop-network.json"

type desktopNetworkState struct {
	SystemProxy bool `json:"systemProxy"`
	Tun         bool `json:"tun"`
}

func (e *Engine) desktopResumeLocked() (desktopNetworkState, error) {
	var saved desktopNetworkState
	if !ownsDesktopTun() {
		return saved, failure("UNSUPPORTED_CAPABILITY", "当前平台没有独立的桌面网络开关", false)
	}
	data, err := readCoreState(e.dataDir, desktopNetworkFile)
	if errors.Is(err, os.ErrNotExist) {
		return saved, nil
	}
	if err != nil {
		return saved, failure("STORAGE_ERROR", "读取上次桌面网络状态失败："+err.Error(), true)
	}
	var stored struct {
		SystemProxy *bool `json:"systemProxy"`
		Tun         *bool `json:"tun"`
	}
	if err := json.Unmarshal(data, &stored); err != nil || stored.SystemProxy == nil || stored.Tun == nil {
		return saved, failure("STORAGE_ERROR", "上次桌面网络状态文件无效", false)
	}
	return desktopNetworkState{SystemProxy: *stored.SystemProxy, Tun: *stored.Tun}, nil
}

// ShutdownDesktop 仅在桌面宿主退出时记录恢复状态，普通断开和 Windows 提权交接均不记录。
func (e *Engine) ShutdownDesktop() error {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.shutdownDesktopLocked()
}

func (e *Engine) shutdownDesktopLocked() error {
	e.waitForRetirementLocked()
	if e.desktopExited {
		return nil
	}
	if !ownsDesktopTun() {
		return failure("UNSUPPORTED_CAPABILITY", "当前平台没有独立的桌面网络开关", false)
	}
	if e.dataDir == "" {
		return failure("NOT_INITIALIZED", "内核尚未初始化", false)
	}
	if e.desktopExitState == nil {
		// 清理失败后重试，保留首次退出时的状态，避免把已拆除的开关覆盖为关闭。
		e.desktopExitState = &desktopNetworkState{SystemProxy: e.systemProxy, Tun: tunActive()}
	}
	data, _ := json.Marshal(e.desktopExitState)
	saveErr := writeCoreState(e.dataDir, desktopNetworkFile, "退出时的网络状态", data)
	proxyErr := e.configureSystemProxyLocked(false)
	if proxyErr == nil {
		e.systemProxy = false
		e.startupRecovery = nil
	}
	// 即使落盘或系统代理恢复失败，仍须尝试拆除虚拟网卡。
	tunErr := stopTun()
	// 只有宿主明确退出且网卡已关闭时，才允许将无法确认的动态 WFP 会话
	// 交给 Windows 随进程回收。普通断开、重连和提权交接仍拒绝叠加新防护。
	guardOnExit := false
	if problem, ok := tunErr.(*APIError); ok && problem.Code == "TUN_GUARD_RESTART_REQUIRED" && proxyErr == nil && saveErr == nil {
		e.appendLog("warning", "虚拟网卡防护将随内核进程退出而释放："+problem.Error())
		guardOnExit = true
		tunErr = nil
	}
	if err := errors.Join(saveErr, proxyErr, tunErr); err != nil {
		return failure("DESKTOP_EXIT_FAILED", err.Error(), true)
	}
	e.cancelPreviewsLocked()
	if proxy := e.mitmProxy; proxy != nil {
		e.mitmProxy = nil
		proxy.stop()
	}
	if e.resourceUpdates == 0 {
		if err := e.stopRuntimeLocked(guardOnExit); err != nil {
			return failure("DESKTOP_EXIT_FAILED", err.Error(), true)
		}
	} else {
		// 下载线程仍可能在写入 Provider，避免在它运行时关闭其对象。
		// 两项系统网络资源已经释放，宿主退出后由系统关掉该进程的本地监听。
		e.stopGeoSchedulerLocked()
		e.stopTrafficLocked()
	}
	e.desktopExited = true
	return nil
}
