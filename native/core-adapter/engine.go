package coreadapter

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/listener"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mihomo/tunnel/statistic"
	logrus "github.com/sirupsen/logrus"
)

// Mihomo 是进程级单例，所有生命周期变更通过同一队列串行提交。
type Engine struct {
	mu             sync.Mutex
	dataDir        string
	port           int
	portFallback   *PortFallback
	state          string
	instanceID     string
	generation     uint64
	revision       string
	configHash     string
	activeConfig   []byte
	sourceConfig   string
	localRuleCount int

	// settings 可包含待重连的偏好，appliedSettings 只记录当前运行配置。
	settings        CoreSettings
	appliedSettings CoreSettings

	resourceUpdates   int
	resourceUpdating  map[string]bool
	pendingGeoReaders map[string]bool
	geoUpdateCancel   context.CancelFunc
	systemDNS         []string
	networkDNS        physicalDNSState
	localIP           string
	localIPRefreshAt  time.Time

	current             *config.Config
	mixedTCP            io.Closer
	mixedUDP            io.Closer
	localListeners      []io.Closer
	dnsListener         *ownedDNSListener
	mode                string
	updateSelection     updateProxySelection
	pendingFallbacks    map[string]*selectionOptions
	retiringConnections chan struct{}
	topology            proxyTopology
	topologySequence    uint64

	allowLAN           bool
	systemProxy        bool
	systemProxySetter  func(bool, int) error
	systemProxySession io.Closer
	desktopTun         *desktopTunDriver
	desktopExitState   *desktopNetworkState
	desktopExited      bool

	startedAt        time.Time
	upBase, downBase int64
	upPeak, downPeak int64
	traffic          trafficRecorder
	lastError        string
	startupRecovery  error
	validator        func([]byte) error

	// 在线诊断和离线预览各自限流，启动前需先取消尚未结束的预览。
	onlineDiagnosisSlots  chan struct{}
	offlineDiagnosisSlots chan struct{}
	previewWorkers        sync.WaitGroup
	previewCancels        map[uint64]context.CancelFunc
	previewSequence       uint64
	previewEpoch          uint64
	previewConfig         previewConfigMemo

	// 日志泵独立于生命周期运行，同时需要两把锁时先取 logWriteMu 再取 logMu。
	logMu        sync.Mutex
	logWriteMu   sync.Mutex
	logDisk      logFileCounts
	logs         logHistory
	logFileError string
	logMinimum   atomic.Int32
	// 运行日志写入开关、最低写入等级与全局保留条数，来自设置并可在 logs.configure 热修改。
	logWriteEnabled atomic.Bool
	logWriteMinimum atomic.Int32
	logRetention    atomic.Int32
	recentRequests  recentRequestHistory
	diagnoses       diagnosisJobs

	dnsMu           sync.Mutex
	dnsRecords      []DNSRecord
	dnsOldest       int
	dnsScope        atomic.Pointer[dnsResolverScope]
	entryReferences atomic.Pointer[entryReferenceState]
	egressCache     map[string]egressCacheEntry
	egressBusy      bool
	serviceSweep    *serviceSweep
	mitmProxy       *mitmProxy
	mitmRecords     mitmRecorder
	mitmKey         mitmKeyState
}

// 权限预检和建卡共用同一平台接口，测试可模拟设备重连和失败回退。
type desktopTunDriver struct {
	preflight func() error
	open      func(LC.Tun, tunBackend) (io.Closer, error)
}

func (e *Engine) preflightTunLocked() error {
	if e.desktopTun != nil {
		return e.desktopTun.preflight()
	}
	return preflightTun()
}

var defaultEngine = NewEngine()

// 普通测速的并发由客户端调度。诊断独立限流，避免大量详细追踪同时占用资源。
const nodeDiagnosisSlots = 9

func NewEngine() *Engine {
	e := &Engine{
		state:                 "stopped",
		instanceID:            newInstanceID(),
		mode:                  appDefaults.Mode,
		port:                  appDefaults.Ports.Mixed,
		settings:              defaultSettings(),
		resourceUpdating:      map[string]bool{},
		dnsRecords:            []DNSRecord{},
		onlineDiagnosisSlots:  make(chan struct{}, nodeDiagnosisSlots),
		offlineDiagnosisSlots: make(chan struct{}, nodeDiagnosisSlots),
		pendingGeoReaders:     map[string]bool{},
		previewCancels:        map[uint64]context.CancelFunc{},
	}
	e.logMinimum.Store(int32(settingsLogLevel(e.settings.LogLevel)))
	e.applyLogSettings(e.settings)
	return e
}

// 运行日志的写入开关、最低等级与保留条数只由日志设置决定，不随内核重启丢失。
func (e *Engine) applyLogSettings(settings CoreSettings) {
	e.logWriteEnabled.Store(settings.LogWrite)
	e.logWriteMinimum.Store(logLevelRank(settings.LogWriteLevel))
	e.logRetention.Store(int32(settings.LogRetention))
}

var instanceFallback atomic.Uint64

func newInstanceID() string {
	var value [16]byte
	if _, err := rand.Read(value[:]); err == nil {
		return hex.EncodeToString(value[:])
	}
	return fmt.Sprintf("%d-%d-%d", os.Getpid(), time.Now().UnixNano(), instanceFallback.Add(1))
}

func (e *Engine) Initialize(dataDir string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	absolute, err := filepath.Abs(dataDir)
	if err != nil || dataDir == "" {
		return failure("INVALID_DIRECTORY", "必须提供应用私有数据目录", false)
	}
	if e.dataDir != "" {
		if e.dataDir == absolute {
			return nil
		}
		return failure("ALREADY_INITIALIZED", "内核运行期间不能切换数据目录", false)
	}
	if err := os.MkdirAll(absolute, 0700); err != nil {
		return failure("STORAGE_ERROR", err.Error(), true)
	}
	if err := os.MkdirAll(filepath.Join(absolute, "providers"), 0700); err != nil {
		return err
	}
	settings, err := loadSettings(absolute)
	if err != nil {
		return err
	}
	// 地理规则在解析配置阶段读取，必须先把随安装包提供的官方数据库落盘。
	if err := seedGeoResources(absolute, openBundledGeoResource); err != nil {
		return failure("STORAGE_ERROR", err.Error(), true)
	}
	e.settings = settings
	e.logMinimum.Store(int32(settingsLogLevel(settings.LogLevel)))
	e.applyLogSettings(settings)
	e.logWriteMu.Lock()
	e.dataDir = absolute
	if err := e.initializeLogFiles(); err != nil {
		e.logMu.Lock()
		e.logFileError = "日志文件初始化失败，内存日志和服务功能仍可使用"
		e.logMu.Unlock()
	}
	e.logWriteMu.Unlock()
	// 清理已到期统计，存储异常不阻碍内核启动。
	if runtime.GOOS != "android" && runtime.GOOS != "ios" {
		_, _ = e.updateTrafficLocked(e.trafficNowLocked(), nil, false, nil)
	}
	C.SetHomeDir(absolute)
	C.Version = mihomoRelease
	// 日志只能由有限环形缓冲区输出，子进程 stdout 专用于 JSON 协议。
	logrus.SetOutput(io.Discard)
	installLogPump(e)
	if mode, err := readRouteMode(absolute); err != nil {
		// 模式偏好损坏时允许按默认规则模式启动；保留原文件，用户重新选择时再覆盖。
		e.appendLog("warning", err.Error())
	} else if mode != "" {
		e.mode = mode
	}
	return nil
}

func (e *Engine) SetValidator(validator func([]byte) error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.validator = validator
}

// 仅由取得独占本机 IPC 后的宿主调用，Init/校验子进程不能恢复系统全局设置。
func (e *Engine) RecoverSystemProxy() error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.dataDir == "" {
		return failure("NOT_INITIALIZED", "内核尚未初始化", false)
	}
	if e.state == "running" {
		return failure("ALREADY_RUNNING", "运行中的内核不能执行启动恢复", false)
	}
	return e.recoverProxyLocked()
}

func (e *Engine) recoverProxyLocked() error {
	if err := e.setPlatformProxyLocked(false, 0); err != nil {
		e.startupRecovery = err
		e.lastError = err.Error()
		e.state = "error"
		return err
	}
	e.startupRecovery = nil
	e.lastError = ""
	if e.current == nil {
		e.state = "stopped"
	}
	return nil
}

func parseCoreConfig(data []byte) (*config.Config, error) {
	cfg, err := executor.ParseWithBytes(data)
	if err != nil {
		return nil, err
	}
	if err := installManagedRemoteRuleVehicles(data, cfg, C.Path.HomeDir()); err != nil {
		closeConfigProviders(cfg)
		return nil, err
	}
	return cfg, nil
}

func (e *Engine) validateLocked(input, mode string) (*ValidationResult, error) {
	return e.validateProfileLocked(input, mode, e.settings, false, false)
}

func (e *Engine) validateProfileLocked(input, mode string, settings CoreSettings, include, renderOnly bool) (*ValidationResult, error) {
	port := e.mixedPortLocked(settings)
	data, hash, err := e.normalizeSettings(input, mode, e.allowLAN, port, settings)
	if err != nil {
		return nil, err
	}
	result := &ValidationResult{ProfileOverrideSupported: true, Valid: true, Hash: hash, Level: "syntax", Warnings: []string{}}
	if include {
		result.Config = string(data)
	}
	// 编辑器仅读取合成文本，不访问 provider 或启动独立校验进程。保存与启动仍须完整校验。
	if renderOnly && include {
		result.Valid = false
		result.Level = "rendered"
		return result, nil
	}
	if e.validator != nil {
		if err := e.validator(data); err != nil {
			return nil, err
		}
		result.Level = "full"
	} else if e.state != "running" {
		if err := validateNormalized(data); err != nil {
			return nil, err
		}
		result.Level = "full"
	} else {
		result.Warnings = append(result.Warnings, "运行中仅进行无副作用预校验，完整校验在确认重新连接后执行")
	}
	return result, nil
}

// 重连预检与实际启动必须使用同一份设置。恢复旧配置时优先使用已生效的快照。
func (e *Engine) startSettingsLocked(options StartOptions) (CoreSettings, error) {
	settings := e.settings
	if options.settingsOverride != nil {
		settings = *options.settingsOverride
	}
	return settingsWithProfile(settings, options.CustomOverride)
}

func (e *Engine) startLocked(options StartOptions) (_ any, startErr error) {
	if e.desktopExited {
		return nil, failure("DESKTOP_EXITING", "桌面内核已经退出", false)
	}
	// 订阅自动应用仅能接替指定运行版本。用户已断开或已切换来源时不能重新接管网络。
	if options.RefreshRevision != "" && (e.state != "running" || e.revision != options.RefreshRevision) {
		return nil, failure("PROFILE_CHANGED", "运行配置已改变，未应用过期的订阅刷新", true)
	}
	if options.HotReloadOnly && (!options.SwitchProfile || e.state != "running" || e.current == nil) {
		return nil, hotProfileReloadUnavailable()
	}
	e.cancelPreviewsLocked()
	if e.resourceUpdates > 0 && e.state != "running" {
		return nil, failure("RESOURCE_BUSY", "资源正在更新，请稍后连接", true)
	}
	if e.state != "running" {
		e.resetPendingGeoReadersLocked()
	}
	if e.startupRecovery != nil {
		if err := e.recoverProxyLocked(); err != nil {
			return nil, err
		}
	}
	settings, err := e.startSettingsLocked(options)
	if err != nil {
		return nil, err
	}
	desiredPort, portFallback, err := e.startPortLocked(settings, options.Port)
	if err != nil {
		return nil, err
	}
	mode := options.Mode
	if mode == "" {
		mode = e.mode
	}
	data, hash, err := e.normalizeSettings(options.Config, mode, e.allowLAN, desiredPort, settings)
	if err != nil {
		return nil, err
	}
	if runtime.GOOS == "android" && len(e.systemDNS) == 0 {
		if err := requireSystemDNS(data); err != nil {
			return nil, err
		}
	}
	if e.state != "running" || options.ConfirmReconnect {
		ports := settings.Ports
		ports.Mixed = desiredPort
		if e.systemProxy && ports.proxyPort() == 0 {
			return nil, failure("SYSTEM_PROXY_PORT_DISABLED", "请先关闭系统代理，再同时禁用 Mixed 与 HTTP 端口；当前服务保持运行", false)
		}
		if err := e.preflightPortsLocked(ports); err != nil {
			return nil, err
		}
		if err := e.preflightDNSListenerLocked(settings, ports); err != nil {
			return nil, err
		}
	}
	if e.state == "running" {
		switchProfile := options.SwitchProfile && (options.ConfirmReconnect || options.HotReloadOnly)
		canReload := switchProfile && e.canReloadProfileLocked(settings, desiredPort, mode, options.Tun)
		if (hash != e.configHash || switchProfile && !canReload) && e.resourceUpdates > 0 {
			return nil, failure("RESOURCE_BUSY", "资源正在更新，新配置暂未应用，当前连接保持运行", true)
		}
		if switchProfile && !canReload {
			// 独立系统 VPN 会收到不能热切换的结果后才断开。先拒绝无效候选，
			// 防止宿主因端口或 TUN 同时发生变化而提前丢弃仍可用的旧配置。
			if hash != e.configHash && (options.HotReloadOnly || e.validator == nil) {
				candidate, err := prepareProfileRuntimeConfig(data, options.DisabledRuleIndices, options.LocalRuleCount)
				if err != nil {
					return nil, err
				}
				closeConfigProviders(candidate)
			}
			if options.HotReloadOnly {
				return nil, hotProfileReloadUnavailable()
			}
		}
		if hash == e.configHash && (!switchProfile || canReload) {
			resetUDP := switchProfile || options.LocalRuleCount != e.localRuleCount ||
				!slices.Equal(e.disabledRoutingIndicesLocked(), options.DisabledRuleIndices)
			if err := applyDisabledRoutingIndices(e.current.Rules, options.DisabledRuleIndices); err != nil {
				return nil, err
			}
			e.updateLocalRuleBoundaryLocked(options.LocalRuleCount)
			e.pendingFallbacks = nil
			if switchProfile {
				e.startTrafficLocked(options.ProfileID)
				e.updateSelection = updateProxySelection{}
				e.egressCache = nil
				// 即使两个订阅配置完全相同，手动选择也属于各自订阅。保留 TCP，重置旧选择与 UDP 路由。
				resetAndRestoreSelections(allProxies(), options.Selections, true, mode == "global", options.SyntheticGlobal)
			} else {
				applySelections(allProxies(), options.Selections)
			}
			e.sourceConfig = options.Config
			e.appliedSettings = settings
			if options.Revision != "" {
				e.revision = options.Revision
			}
			if resetUDP {
				e.resetUDPRoutesLocked()
			}
			return e.snapshotLocked(), nil
		}
		if canReload {
			return e.reloadProfileLocked(options, data, hash, settings)
		}
		if options.RefreshRevision != "" && !options.SwitchProfile {
			applied, err := e.refreshRoutingLocked(data, options.DisabledRuleIndices, options.LocalRuleCount)
			if err != nil {
				return nil, err
			}
			if applied {
				e.pendingFallbacks = nil
				applySelections(allProxies(), options.Selections)
				e.activeConfig, e.configHash = data, hash
				e.sourceConfig, e.revision = options.Config, options.Revision
				e.appliedSettings = settings
				e.egressCache = nil
				e.resetUDPRoutesLocked()
				if options.RuleHotOnly {
					closed := e.closeReroutedTCPConnectionsLocked()
					if closed > 0 {
						e.appendLog("info", fmt.Sprintf("自定义规则已热应用：新连接按新规则分流，已关闭 %d 条需改道的 TCP 连接并刷新 UDP 分流", closed))
					} else {
						e.appendLog("info", "自定义规则已热应用：新连接按新规则分流，现有 TCP 连接无需改道，已刷新 UDP 分流")
					}
				} else {
					e.appendLog("info", "已热更新订阅，保留 TCP 连接并刷新 UDP 分流")
				}
				return e.snapshotLocked(), nil
			}
		}
		if options.ConfirmReconnect {
			options.Mode = mode
			return e.reconnectLocked(options, e.allowLAN)
		}
		return nil, failure("RECONNECT_REQUIRED", "新配置尚未应用，当前连接保持运行", false)
	}
	if options.Tun != nil && *options.Tun {
		if err := e.preflightTunLocked(); err != nil {
			return nil, err
		}
	}
	if e.validator != nil && !options.validatedHandoff {
		if err := e.validator(data); err != nil {
			return nil, err
		}
	}
	cfg, err := prepareProfileRuntimeConfig(data, options.DisabledRuleIndices, options.LocalRuleCount)
	if err != nil {
		return nil, err
	}
	e.state = "starting"
	// 正式绑定前端口仍可能被其他进程占用。启动失败时关闭候选配置的监听并停止后台任务。
	// 启动请求直接返回端口冲突错误，端口释放后可重试。
	defer func() {
		if e.state != "starting" {
			return
		}
		e.state, e.lastError = "error", "内核启动异常，请重试"
		if startErr != nil {
			e.lastError = startErr.Error()
		}
		var api *APIError
		if errors.As(startErr, &api) && api.Code == "PORT_IN_USE" {
			e.state = "stopped"
		}
		e.setDNSResolverScope(nil)
		e.resetEntryReferences(nil)
		e.stopDNSListenerLocked()
		e.stopMixedLocked()
		closeConfigProviders(cfg)
		stopRuntimeBackground()
		executor.Shutdown()
	}()
	if err := e.applyRuntimeCoreLocked(cfg, true, func() error {
		// 等待 provider 公开真实成员，在任何本地监听接收请求之前落实手动选择。
		resetAndRestoreSelections(cfg.Proxies, options.runtimeSelections.forProxies(cfg.Proxies), false, cfg.General.Mode == tunnel.Global, options.SyntheticGlobal)
		applySelections(cfg.Proxies, options.Selections)
		return nil
	}); err != nil {
		return nil, err
	}
	listener.SetAllowLan(cfg.General.AllowLan)
	listener.SetBindAddress(cfg.General.BindAddress)
	inbound.NodexSetLANAccess(cfg.General.LanAllowedIPs, cfg.General.LanDisAllowedIPs)
	if err := e.startLocalListenersLocked(cfg); err != nil {
		return nil, err
	}
	if err := e.startDNSListenerLocked(settings); err != nil {
		return nil, err
	}
	e.current = cfg
	publishProxyIndex(cfg.Proxies, cfg.Providers)
	e.port = desiredPort
	e.portFallback = portFallback
	e.mode = cfg.General.Mode.String()
	e.configHash = hash
	e.activeConfig = cloneBytes(data)
	e.sourceConfig = options.Config
	e.localRuleCount = options.LocalRuleCount
	e.appliedSettings = settings
	e.logMinimum.Store(int32(settingsLogLevel(settings.LogLevel)))
	e.applyLogSettings(settings)
	e.revision = options.Revision
	if e.revision == "" {
		e.revision = hash
	}
	e.generation++
	e.startedAt = time.Now()
	e.upBase, e.downBase = statistic.DefaultManager.Total()
	e.upPeak, e.downPeak = 0, 0
	e.state = "running"
	e.startDNSWatcherLocked()
	e.lastError = ""
	e.startTrafficLocked(options.ProfileID)
	if cfg.General.GeoAutoUpdate {
		e.startGeoSchedulerLocked(cfg.General.GeoUpdateInterval)
	}
	if options.Tun != nil && *options.Tun && ownsDesktopTun() {
		if err := e.setTunLocked(true); err != nil {
			e.appendLog("warning", err.Error())
			// 显式要求随配置一起建立的 Mac TUN 失败时回滚本次启动。
			// 首页独立开关经 core.tun 执行，失败时保留正在工作的本地代理。
			if runtime.GOOS == "darwin" {
				if cleanup := e.stopRuntimeLocked(false); cleanup != nil {
					return nil, failure("TUN_START_FAILED", err.Error()+"；"+cleanup.Error(), true)
				}
			}
			return nil, err
		}
	}
	e.appendLog("info", "内核已启动，配置版本 "+e.revision)
	return e.snapshotLocked(), nil
}

// 在停机前保存已生效的配置。端口和设置都取值副本，避免之后的启动覆盖回退所需的值。
func (e *Engine) currentStartOptionsLocked() StartOptions {
	settings, port := e.appliedSettings, e.port
	return StartOptions{
		Config:              e.sourceConfig,
		CustomOverride:      settings.profileText(),
		Revision:            e.revision,
		ProfileID:           e.traffic.profile,
		Mode:                e.mode,
		Port:                &port,
		LocalRuleCount:      e.localRuleCount,
		DisabledRuleIndices: e.disabledRoutingIndicesLocked(),
		settingsOverride:    &settings,
	}
}

// 重启只使用已生效的订阅、设置和端口，不应用待确认的配置。监听地址或地理资源
// 变化无需重新创建系统 TUN；恢复失败时则释放它，避免设备流量进入没有内核的 VPN。
func (e *Engine) restartCurrentLocked(allowLAN bool) (any, error) {
	options := e.currentStartOptionsLocked()
	options.keepPlatformTun = true
	data, err := e.reconnectLocked(options, allowLAN)
	if err != nil && e.state != "running" {
		if closeErr := stopTun(); closeErr != nil && ownsDesktopTun() {
			return nil, failure("RESTORE_FAILED", err.Error()+"；"+closeErr.Error(), true)
		}
	}
	return data, err
}

func (e *Engine) reconnectLocked(options StartOptions, allowLAN bool) (any, error) {
	if e.validator != nil {
		port := e.port
		if options.Port != nil {
			port = *options.Port
		}
		settings, err := e.startSettingsLocked(options)
		if err != nil {
			return nil, err
		}
		data, _, err := e.normalizeSettings(options.Config, options.Mode, allowLAN, port, settings)
		if err != nil {
			return nil, err
		}
		if err := e.validator(data); err != nil {
			return nil, err
		}
	}
	oldTun, oldProxy, oldLAN := tunActive(), e.systemProxy, e.allowLAN
	selections := restorableSelections()
	old := e.currentStartOptionsLocked()
	old.Tun = &oldTun
	old.Selections = selections
	if options.ProfileID == "" && !options.SwitchProfile {
		options.ProfileID = old.ProfileID
	}
	if options.Tun == nil {
		options.Tun = &oldTun
	}
	if !options.SwitchProfile {
		// 保存的名称失效时，不能覆盖仍属于当前组的内核显式选择。
		options.runtimeSelections = captureReconnectSelections(selections)
	}
	if err := e.stopForRestartLocked(options.keepPlatformTun); err != nil {
		return nil, err
	}
	options.ConfirmReconnect = false
	options.RefreshRevision = ""
	e.allowLAN = allowLAN
	_, err := e.startLocked(options)
	if err == nil && oldProxy {
		err = e.configureSystemProxyLocked(true)
		e.systemProxy = err == nil
	}
	if err == nil {
		return e.snapshotLocked(), nil
	}
	// 新监听建立后才启用系统代理或 TUN。启用失败时先释放新监听，再回滚配置。
	if e.state == "running" {
		if stopErr := e.stopForRestartLocked(options.keepPlatformTun); stopErr != nil {
			return nil, stopErr
		}
	}
	// 通配监听可能与另一网卡的同端口冲突。恢复原监听范围后再启动旧配置。
	e.allowLAN = oldLAN
	if _, restoreErr := e.startLocked(old); restoreErr != nil {
		// 创建桌面网卡时本地代理和 DNS 已在监听。若回退时建卡失败，
		// 须释放该实例的监听端口，以便后续重试。
		var cleanupErr error
		if e.state == "running" && ownsDesktopTun() {
			cleanupErr = e.stopRuntimeLocked(false)
		}
		e.state = "error"
		e.lastError = "新配置启动失败，旧配置恢复也失败，请重新连接"
		if cleanupErr != nil {
			e.lastError += "；" + cleanupErr.Error()
		}
		return nil, failure("RESTORE_FAILED", e.lastError, true)
	}
	if oldProxy {
		if restoreErr := e.configureSystemProxyLocked(true); restoreErr != nil {
			return nil, failure("RESTORE_FAILED", "已恢复原内核配置，但系统代理未恢复："+restoreErr.Error(), true)
		}
		e.systemProxy = true
	}
	return nil, failure("RELOAD_FAILED", "新配置启动失败，已恢复上次成功配置："+err.Error(), true)
}

func (e *Engine) stopLocked() error {
	return e.stopForRestartLocked(false)
}

func (e *Engine) stopForRestartLocked(keepPlatformTun bool) error {
	e.cancelPreviewsLocked()
	if e.resourceUpdates > 0 {
		return failure("RESOURCE_BUSY", "资源正在更新，请稍后断开", true)
	}
	if err := e.setPlatformProxyLocked(false, 0); err != nil {
		return err
	}
	e.systemProxy = false
	e.startupRecovery = nil
	return e.stopRuntimeLocked(keepPlatformTun)
}

func (e *Engine) stopRuntimeLocked(keepPlatformTun bool) error {
	if e.state == "stopped" {
		if !keepPlatformTun && ownsDesktopTun() {
			return stopTun()
		}
		return nil
	}
	var tunErr error
	e.state = "stopping"
	tunnel.OnSuspend()
	tunnel.NodexStopPending()
	e.stopDNSWatcherLocked()
	e.setDNSResolverScope(nil)
	e.resetEntryReferences(nil)
	e.stopGeoSchedulerLocked()
	if keepPlatformTun {
		// 保留手机系统分配的 VPN 描述符与 protect 回调。暂停新流量并等待正在
		// 匹配规则的请求退出，下一次 ApplyConfig 会恢复同一 TUN 的转发。
		tunnel.UpdateRules(nil, nil, nil)
	} else {
		// 拆网卡失败也必须继续释放本地监听、连接和后台任务，末尾再上报错误。
		if err := stopTun(); err != nil && ownsDesktopTun() {
			tunErr = err
		}
	}
	e.stopDNSListenerLocked()
	e.stopMixedLocked()
	activeProxyIndex.Store(nil)
	// 停止内核才需要关闭所有连接，手动切换节点由对应策略组单独处理。
	statistic.DefaultManager.Range(func(c statistic.Tracker) bool { _ = c.Close(); return true })
	e.stopTrafficLocked()
	stopRuntimeBackground()
	executor.Shutdown()
	if e.current != nil {
		closeConfigProviders(e.current)
	}
	e.current = nil
	e.pendingFallbacks = nil
	e.topology = proxyTopology{}
	e.state = "stopped"
	e.logMinimum.Store(int32(settingsLogLevel(e.settings.LogLevel)))
	e.applyLogSettings(e.settings)
	if tunErr != nil {
		e.lastError = tunErr.Error()
		e.appendLog("warning", e.lastError)
		return tunErr
	}
	e.appendLog("info", "用户已断开连接")
	return nil
}

func ValidateStandalone(dataDir string, data []byte) string {
	if err := defaultEngine.Initialize(dataDir); err != nil {
		return encodeReply(nil, err)
	}
	return encodeReply(map[string]bool{"valid": true}, validateNormalized(data))
}
