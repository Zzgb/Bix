import AppKit
import Combine
import Darwin
import Foundation
import ServiceManagement
import UserNotifications
import SwiftUI

/// 连接状态指示灯：normal 绿灯（一切正常；运行中的直连模式也视为正常）、
/// warning 橙灯（内核已连接但所选节点无法连通/超时）、error 红灯（内核或节点未连接）、busy 橙灯（处理中）。
enum CoreConnectionLight {
  case normal
  case warning
  case error
  case busy
}

/// 系统通知项分类：通知设置页按分类分页展示。
enum NoticeCategory: String, CaseIterable, Identifiable {
  case subscription
  case connection
  case profiles
  case rules
  case latency
  case maintenance
  case account
  case misc

  var id: String { rawValue }

  var title: String {
    switch self {
    case .subscription: return "订阅同步"
    case .connection: return "连接与开关"
    case .profiles: return "配置管理"
    case .rules: return "规则"
    case .latency: return "节点测速"
    case .maintenance: return "数据维护"
    case .account: return "账号与钥匙串"
    case .misc: return "其他"
    }
  }
}

/// 单个可配置的系统通知项：默认开启；关闭后不再发系统通知，事件仍写入运行日志。
struct NoticeItem: Identifiable, Hashable {
  let id: String
  let category: NoticeCategory
  let title: String

  /// 全部通知项：与代码中 notify(_:) 调用点一一对应，设置页按分类分页展示。
  static let all: [NoticeItem] = [
    .autoUpdateFailed, .refreshBlocked,
    .startFailed, .stopFailed, .modeSwitchFailed, .directModeBlocked, .nodeSwitchFailed,
    .networkSwitchPending, .networkSwitchFailed, .connectedWithWarnings, .networkPreferenceSaveFailed,
    .importFailed, .importBlocked, .deleteFailed, .copyLinkBlocked,
    .rulesBlocked, .rulesToggleFailed, .rulesImportNoChange,
    .latencySummaryFailures, .latencyBlocked,
    .maintenanceClearFailed, .maintenanceFileMissing,
    .keychainSaveFailed, .accountFileError, .accountImportCollision,
    .miscBlocked, .closeConnectionFailed, .startupToggleFailed,
  ]

  static func items(in category: NoticeCategory) -> [NoticeItem] {
    all.filter { $0.category == category }
  }

  // MARK: 订阅同步
  static let autoUpdateFailed = NoticeItem(id: "autoUpdateFailed", category: .subscription, title: "订阅自动更新失败")
  static let refreshBlocked = NoticeItem(id: "refreshBlocked", category: .subscription, title: "刷新/更新被拦截提示")

  // MARK: 连接与开关
  static let startFailed = NoticeItem(id: "startFailed", category: .connection, title: "启动失败")
  static let stopFailed = NoticeItem(id: "stopFailed", category: .connection, title: "停止失败")
  static let modeSwitchFailed = NoticeItem(id: "modeSwitchFailed", category: .connection, title: "切换出站模式失败")
  static let directModeBlocked = NoticeItem(id: "directModeBlocked", category: .connection, title: "直连模式提示")
  static let nodeSwitchFailed = NoticeItem(id: "nodeSwitchFailed", category: .connection, title: "切换节点失败")
  static let networkSwitchPending = NoticeItem(id: "networkSwitchPending", category: .connection, title: "系统代理/TUN 未确认生效")
  static let networkSwitchFailed = NoticeItem(id: "networkSwitchFailed", category: .connection, title: "系统代理/TUN 开关失败")
  static let connectedWithWarnings = NoticeItem(id: "connectedWithWarnings", category: .connection, title: "连接附带的警告")
  static let networkPreferenceSaveFailed = NoticeItem(id: "networkPreferenceSaveFailed", category: .connection, title: "保存网络开关偏好失败")

  // MARK: 配置管理
  static let importFailed = NoticeItem(id: "importFailed", category: .profiles, title: "导入本地配置失败")
  static let importBlocked = NoticeItem(id: "importBlocked", category: .profiles, title: "导入/删除被拦截提示")
  static let deleteFailed = NoticeItem(id: "deleteFailed", category: .profiles, title: "删除配置失败")
  static let copyLinkBlocked = NoticeItem(id: "copyLinkBlocked", category: .profiles, title: "无链接可复制提示")

  // MARK: 规则
  static let rulesBlocked = NoticeItem(id: "rulesBlocked", category: .rules, title: "规则操作被拦截提示")
  static let rulesToggleFailed = NoticeItem(id: "rulesToggleFailed", category: .rules, title: "启停规则失败")
  static let rulesImportNoChange = NoticeItem(id: "rulesImportNoChange", category: .rules, title: "导入规则无新增")

  // MARK: 节点测速
  static let latencySummaryFailures = NoticeItem(id: "latencySummaryFailures", category: .latency, title: "节点测速存在失败")
  static let latencyBlocked = NoticeItem(id: "latencyBlocked", category: .latency, title: "测速前置提示")

  // MARK: 数据维护
  static let maintenanceClearFailed = NoticeItem(id: "maintenanceClearFailed", category: .maintenance, title: "清空日志/统计失败")
  static let maintenanceFileMissing = NoticeItem(id: "maintenanceFileMissing", category: .maintenance, title: "日志文件不可用提示")

  // MARK: 账号与钥匙串
  static let keychainSaveFailed = NoticeItem(id: "keychainSaveFailed", category: .account, title: "保存钥匙串凭据失败")
  static let accountFileError = NoticeItem(id: "accountFileError", category: .account, title: "配置文件读取失败")
  static let accountImportCollision = NoticeItem(id: "accountImportCollision", category: .account, title: "导入撞链接提示")

  // MARK: 其他
  static let miscBlocked = NoticeItem(id: "miscBlocked", category: .misc, title: "操作前置提示")
  static let closeConnectionFailed = NoticeItem(id: "closeConnectionFailed", category: .misc, title: "关闭连接失败")
  static let startupToggleFailed = NoticeItem(id: "startupToggleFailed", category: .misc, title: "设置自启动失败")
}

/// 单条订阅最近一次在线同步失败的原因与发生时间；同步成功后记录被清除。
struct ProfileSyncFailure: Codable, Equatable {
  var message: String
  var at: Date
}

/// 原生 macOS 客户端的核心状态。直接通过 NodexApple 的原生内核控制器
/// 轮询 `core.snapshot` 并下发命令，不经过 JavaScript 层。
@MainActor
final class CoreStore: ObservableObject {
  static let shared = CoreStore()

  @Published private(set) var snapshot: NativeCoreSnapshot?
  @Published private(set) var profiles: [NativeStoredProfile] = []
  @Published private(set) var storedActiveProfileId: String?
  @Published private(set) var todayTraffic: Int64?
  @Published private(set) var systemProxyPreference = true
  @Published private(set) var tunPreference = false
  @Published private(set) var startupEnabled = false
  @Published private(set) var startupRequiresApproval = false
  @Published private(set) var busy = false
  @Published private(set) var toast: String?
  @Published private(set) var toastIsError = false
  @Published private(set) var problem: String?
  @Published private(set) var lastObservedAt: Date?
  @Published private(set) var connections: [NativeConnectionRecord] = []
  @Published private(set) var connectionsError: String?
  @Published private(set) var connectionsActiveCount = 0
  @Published private(set) var connectionsClosedCount = 0
  @Published private(set) var connectionsMatchedCount = 0
  @Published private(set) var connectionsPage = 0
  @Published private(set) var connectionsPageSize = 10
  @Published private(set) var connectionSort = "time"
  @Published private(set) var connectionSortDescending = true
  private let connectionSortKey = "nodex.native.connections.sort"
  private let connectionSortDescendingKey = "nodex.native.connections.sort-descending"
  var connectionsPageCount: Int { max(1, Int(ceil(Double(connectionsMatchedCount) / Double(max(1, connectionsPageSize))))) }
  @Published private(set) var trafficRetentionDays = 7
  private let connectionPageSizeKey = "nodex.native.connections.page-size"
  private let resumeOnLaunchKey = "nodex.native.resume-on-launch"
  private var shouldResumeAfterRelaunch = false
  /// 单条连接在菜单里的实时速率（字节/秒），上传与下载分开。
  struct MenuConnectionRate: Equatable {
    var up: Int64
    var down: Int64
  }

  /// 菜单栏活跃连接列表：只保留当前确实有流量的连接，按实时速率从高到低取前 N 条，并带上各自的实时速率（字节/秒）。
  @Published private(set) var menuConnections: [NativeConnectionRecord] = []
  @Published private(set) var menuConnectionRates: [String: MenuConnectionRate] = [:]
  /// 是否已完成至少一轮「上一帧 → 当前帧」的速率采样；未完成时菜单显示「正在统计速率…」而不是空列表。
  @Published private(set) var menuConnectionsReady = false
  /// 内核活动表中的活跃连接总数，与首页「活跃连接」计数同源；列表只展示其中按速率排名的前 N 条。
  @Published private(set) var menuActiveConnectionsCount = 0
  private var menuConnectionSamples: [String: (up: Int64, down: Int64, at: Date)] = [:]
  /// 从菜单跳转到首页时要定位高亮的连接；token 每次自增以便重复触发。
  @Published private(set) var focusedConnectionId: String?
  @Published private(set) var focusedConnectionToken = 0
  /// 系统通知授权状态（供设置页显示与重新授权入口）：authorized / provisional / denied / notDetermined / unknown。
  @Published private(set) var notificationPermissionStatus = "unknown"
  @Published private(set) var statistics: NativeTrafficResult?
  @Published private(set) var statisticsError: String?
  /// 当前订阅配置中的规则列表与运行中命中/停用状态（规则页使用）。
  @Published private(set) var configRules: [NativeConfigRule] = []
  @Published private(set) var liveRuleHits: [NativeRuleHit] = []
  @Published private(set) var rulesError: String?
  /// 本机保存的停用规则序号：profileId → Set<index>。只由规则页实时切换或内核实际状态更新。
  @Published private(set) var disabledRulesByProfile: [String: Set<Int>] = [:]
  /// 用户自定义规则：全局保存在用户目录的加密记录里，不隶属于任何订阅，删除或更换订阅都不丢失。
  @Published private(set) var customRules: [NativeCustomRule] = []
  /// 菜单「添加规则…」带入的上下文；RulesView 消费后打开预填编辑器。
  @Published private(set) var ruleDraftRequest: RuleDraftContext?
  /// 活跃连接快捷规则的「编辑已有规则」请求：域名已被现有自定义规则覆盖时，直接进编辑而不是新建。
  @Published private(set) var ruleEditRequest: RuleEditorRequest?
  /// 规则命中通知的状态（内存计数基线 + 上次提醒时间持久化）。
  private var lastRuleHitCounts: [Int: UInt64] = [:]
  /// 命中基线键：运行版本 + 规则代数。规则增删改会重建内核规则实例（计数器归零、序号可能偏移），
  /// 基线必须随之失效，否则通知会被旧计数压制。
  private var ruleHitBaselineKey: String?
  private var customRulesGeneration = 0
  private var lastRuleNotifyAt: [String: Date] = [:]
  private var nextRuleNotifyCheck: Date = .distantPast
  private var notificationAuthorized = false
  private let ruleNotifyAtKey = "nodex.native.rule-notify.v1"
  /// 原生链式节点（按订阅归属）与最近一次配置编译时的不可用原因。
  @Published private(set) var proxyChainsByProfile: [String: [NativeProxyChain]] = [:]
  @Published private(set) var chainCompileIssues: [String: String] = [:]
  private let proxyChainsKey = "nodex.native.proxy-chains.v1"
  private var quickAddAppName: String?
  private var quickAddAppPath: String?
  private var quickAddBundleId: String?
  private var lastForegroundAppName: String?
  private var lastForegroundAppPath: String?
  private var lastForegroundBundleId: String?
  private var configRulesKey: String?
  private let disabledRulesKey = "nodex.native.disabled-rules.v1"
  /// 旧版按订阅保存的自定义规则（仅用于一次性迁移）。
  private let customRulesKey = "nodex.native.custom-rules.v1"
  private let customRulesUserKey = "nodex.native.custom-rules.user.v1"
  /// 未连接时的离线节点预览（由原生 Swift 解析已保存配置得到，仅用于展示与预选）。
  @Published private(set) var offlinePreview: OfflinePreview?
  /// 离线预选：profileId → (策略组名 → 节点名)。连接时作为 core.start 的 selections 下发。
  @Published private(set) var offlineSelections: [String: [String: String]] = [:]
  @Published private(set) var refreshingProfileId: String?
  /// 定时/全部更新期间正在更新的订阅 id（与手动刷新的 refreshingProfileId 分开，避免互相覆盖）。
  @Published private(set) var autoUpdatingProfileIds: Set<String> = []
  /// 订阅定时更新设置与状态（原生 UserDefaults，默认开启、间隔 6 小时）。
  @Published private(set) var autoUpdateEnabled = true
  @Published private(set) var autoUpdateIntervalHours = 6
  @Published private(set) var autoUpdateRunning = false
  @Published private(set) var autoUpdateLastRun: Date?
  @Published private(set) var autoUpdateSummary: String?
  /// 订阅同步失败记录（按配置 id）：用于订阅卡片显示「同步是否正常」，同步成功后清除。
  @Published private(set) var profileSyncFailures: [String: ProfileSyncFailure] = [:]
  /// 已删除订阅的历史名称（id → 名称）：删除订阅只移除配置与链接，历史流量统计仍保留并可按名称查看。
  @Published private(set) var archivedProfiles: [String: String] = [:]
  /// 原生进程实时物理内存与自动内存保护状态。
  @Published private(set) var nativeFootprintBytes: UInt64?
  @Published private(set) var memoryGuardEnabled = true
  @Published private(set) var memoryGuardLastAction: String?
  /// 浏览器自动化授权状态（bundleId → allowed / denied）；拒绝后不再自动触发 osascript 请求。
  @Published private(set) var browserAutomationStates: [String: String] = [:]
  @Published private(set) var browserPermissionNotice: String?
  private let browserAutomationStatesKey = "nodex.native.browser-automation.v1"
  /// 节点延迟测试设置、缓存结果与批量进度。
  @Published private(set) var latencyTestURL = NodeLatencyDefaults.url
  @Published private(set) var latencyTestTimeoutMs = NodeLatencyDefaults.timeoutMs
  @Published private(set) var nodeLatenciesByProfile: [String: [String: NativeNodeLatency]] = [:]
  @Published private(set) var latencyTestingNodes: Set<String> = []
  @Published private(set) var latencyBatchRunning = false
  @Published private(set) var latencyBatchDone = 0
  @Published private(set) var latencyBatchTotal = 0
  private let nodeTestSettingsKey = "nodex.native.node-test.v1"
  private let nodeLatencyCacheKey = "nodex.native.node-latency.v1"
  /// 自动节点健康探测：连接状态下按设置间隔（最低 1 分钟）对当前所选节点测速一次，供状态灯与延迟徽标使用。
  @Published private(set) var autoNodeProbeIntervalMinutes = 1
  private var autoNodeProbeRunning = false
  private var lastAutoNodeProbeKey = ""
  private var lastAutoNodeProbeAt = Date.distantPast
  private let autoNodeProbeIntervalKey = "nodex.native.node-probe.intervalMinutes"
  static let autoNodeProbeIntervalOptions = [1, 2, 5, 10, 15, 30, 60]
  private var autoNodeProbeInterval: TimeInterval { TimeInterval(autoNodeProbeIntervalMinutes * 60) }
  private var memoryGuardTask: Task<Void, Never>?
  private let memoryGuardEnabledKey = "nodex.native.memory-guard.enabled"
  private let memorySoftLimitBytes: UInt64 = 180 * 1024 * 1024
  private let memoryHardLimitBytes: UInt64 = 300 * 1024 * 1024
  /// 界面交互状态：主窗口可见或菜单面板打开时才高频轮询与刷新明细页，降低后台 CPU/耗电。
  @Published private(set) var isMainWindowVisible = true
  @Published private(set) var isMenuPanelOpen = false
  var isInteractive: Bool { isMainWindowVisible || isMenuPanelOpen }
  private var offlinePreviewKey: String?
  private let offlineSelectionsKey = "nodex.native.offline-selections.v1"

  private let vpn = NodexVPNController.shared
  private let store = NodexSecureStore()
  private let clientStateKey = "nodex.client.v1"
  private let desktopNetworkKey = "nodex.desktop-network.v1"
  private var pollTask: Task<Void, Never>?
  private var autoUpdateTask: Task<Void, Never>?
  private var toastTask: Task<Void, Never>?
  private let autoUpdateEnabledKey = "nodex.native.auto-update.enabled"
  private let autoUpdateIntervalKey = "nodex.native.auto-update.intervalHours"
  private let autoUpdateLastByProfileKey = "nodex.native.auto-update.lastByProfile.v1"
  private let autoUpdateLastRunKey = "nodex.native.auto-update.lastRun.v1"
  private let profileSyncFailuresKey = "nodex.native.profile-sync-failures.v1"
  private let archivedProfilesKey = "nodex.native.archived-profiles.v1"
  private var autoUpdateLastByProfile: [String: Double] = [:]
  private var trafficFetchedAt: Date?
  private var trafficProfileId: String?
  /// 每个通知项的开关（id → 是否发系统通知），默认开启；关闭后事件仍写入运行日志。
  @Published private(set) var noticeSettings: [String: Bool] = [:]
  private let noticeSettingsKey = "nodex.native.notice-settings.v1"

  private init() {
    shouldResumeAfterRelaunch = UserDefaults.standard.bool(forKey: resumeOnLaunchKey)
    UserDefaults.standard.removeObject(forKey: resumeOnLaunchKey)
    store.migrateLegacyPlaintextRecords()
    loadProfiles()
    loadOfflineSelections()
    loadDisabledRules()
    loadCustomRules()
    loadRuleNotifyTimestamps()
    loadProxyChains()
    loadDesktopNetworkPreferences()
    let savedPageSize = UserDefaults.standard.integer(forKey: connectionPageSizeKey)
    connectionsPageSize = (savedPageSize == 5 || savedPageSize == 10) ? savedPageSize : 10
    let savedSort = UserDefaults.standard.string(forKey: connectionSortKey) ?? "time"
    connectionSort = ["time", "upload", "download", "traffic"].contains(savedSort) ? savedSort : "time"
    if UserDefaults.standard.object(forKey: connectionSortDescendingKey) != nil {
      connectionSortDescending = UserDefaults.standard.bool(forKey: connectionSortDescendingKey)
    }
    loadAutoUpdateSettings()
    loadAutoNodeProbeSettings()
    loadProfileSyncFailures()
    loadArchivedProfiles()
    // 账号登录状态不再保存：清理历史遗留的会话记录与旧键，旧令牌不继续留在本机。
    try? store.remove(FlybitSessionStorage.sessionKey)
    scrubLegacySessionFromClientState()
    UserDefaults.standard.removeObject(forKey: FlybitSessionStorage.legacyDismissedKey)
    if UserDefaults.standard.object(forKey: memoryGuardEnabledKey) != nil {
      memoryGuardEnabled = UserDefaults.standard.bool(forKey: memoryGuardEnabledKey)
    }
    if let data = UserDefaults.standard.data(forKey: browserAutomationStatesKey),
       let decoded = try? JSONDecoder().decode([String: String].self, from: data) { browserAutomationStates = decoded }
    if let saved = UserDefaults.standard.dictionary(forKey: nodeTestSettingsKey) as? [String: Any] {
      if let url = saved["url"] as? String, !url.isEmpty { latencyTestURL = url }
      if let timeout = saved["timeoutMs"] as? Int, NodeLatencyDefaults.timeoutRange.contains(timeout) { latencyTestTimeoutMs = timeout }
    }
    if let decoded = loadSecureValue([String: [String: NativeNodeLatency]].self, secureKey: "secure." + nodeLatencyCacheKey, legacyDefaultKey: nodeLatencyCacheKey) {
      nodeLatenciesByProfile = decoded
    }
    noticeSettings = (UserDefaults.standard.dictionary(forKey: noticeSettingsKey) as? [String: Bool]) ?? [:]
    refreshStartup()
  }

  deinit {
    pollTask?.cancel()
    autoUpdateTask?.cancel()
    memoryGuardTask?.cancel()
    toastTask?.cancel()
  }

  // MARK: - 轮询

  func startPolling() {
    guard pollTask == nil else { return }
    pollTask = Task { [weak self] in
      await self?.pollLoop()
    }
    if autoUpdateTask == nil {
      autoUpdateTask = Task { [weak self] in
        await self?.autoUpdateLoop()
      }
    }
    if memoryGuardTask == nil {
      memoryGuardTask = Task { [weak self] in
        await self?.memoryGuardLoop()
      }
    }
  }

  // MARK: - 实时内存监测与保护（类似小火箭：高占用时释放连接/缓存）

  private static func currentPhysFootprint() -> UInt64? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
      }
    }
    return result == KERN_SUCCESS ? UInt64(info.phys_footprint) : nil
  }

  private func memoryGuardLoop() async {
    while !Task.isCancelled {
      let footprint = Self.currentPhysFootprint()
      if let footprint { nativeFootprintBytes = footprint }
      if let footprint, footprint >= memorySoftLimitBytes {
        await runMemoryGuard(footprint: footprint)
      }
      do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { break }
    }
  }

  func setMemoryGuardEnabled(_ enabled: Bool) {
    memoryGuardEnabled = enabled
    UserDefaults.standard.set(enabled, forKey: memoryGuardEnabledKey)
  }

  private func runMemoryGuard(footprint: UInt64) async {
    guard memoryGuardEnabled else { return }
    let hadCaches = !connections.isEmpty || statistics != nil || !liveRuleHits.isEmpty
    clearTransientCaches()
    if footprint < memoryHardLimitBytes {
      if hadCaches { memoryGuardLastAction = "内存占用偏高，已清理明细缓存" }
      return
    }
    guard isRunning, !busy, !autoUpdateRunning else { return }
    guard let instance = snapshot?.instanceId, !instance.isEmpty else { return }
    await refreshConnections()
    guard !connections.isEmpty else {
      memoryGuardLastAction = "内存占用偏高（\(nodexBytes(Int64(footprint)))），当前无可断开的连接"
      return
    }
    // 优先关闭开始时间最早的连接，每轮最多 8 条，保留最新连接；若仍偏高下一轮继续。
    let ordered = connections.sorted { ($0.startedAt ?? "") < ($1.startedAt ?? "") }
    var closed = 0
    for victim in ordered.prefix(8) {
      do {
        _ = try await vpn.request("core.closeConnection", ["id": victim.id, "instanceId": instance])
        closed += 1
      } catch {
        break
      }
    }
    if closed > 0 {
      await refreshConnections()
      await refreshSnapshot()
      let message = "内存占用偏高（\(nodexBytes(Int64(footprint)))），已自动断开 \(closed) 条较早的连接"
      memoryGuardLastAction = message
      // 动作结果在设置页内联显示，只记日志不弹通知。
      logEvent(message, level: "warning")
    }
  }

  /// 菜单面板打开时立即刷新一次，避免等待下一次轮询。
  func refreshNow() {
    Task {
      await refreshSnapshot()
      await refreshTodayTrafficIfNeeded()
    }
  }

  private func pollLoop() async {
    while !Task.isCancelled {
      await refreshSnapshot()
      await refreshTodayTrafficIfNeeded()
      maybeAutoProbeSelectedNode()
      // 命中通知检查搭车主轮询：按用户设定的最小间隔限频，不加独立任务。
      if isRunning, hasNotifyRules, Date() >= nextRuleNotifyCheck {
        nextRuleNotifyCheck = Date().addingTimeInterval(TimeInterval(currentMinNotifyInterval()))
        await checkRuleNotifications()
      }
      let active = isRunning || snapshot?.isChanging == true
      let fast = isInteractive
      // 运行中：可见 1s / 后台 3s；停止：可见 3s / 后台 10s。
      let nanoseconds: UInt64 = active ? (fast ? 1_000_000_000 : 3_000_000_000) : (fast ? 3_000_000_000 : 10_000_000_000)
      do { try await Task.sleep(nanoseconds: nanoseconds) } catch { break }
    }
  }

  func setMainWindowVisible(_ visible: Bool) {
    if isMainWindowVisible != visible {
      isMainWindowVisible = visible
      // 主窗口隐藏时释放连接/日志/统计明细缓存，恢复可见后各页任务会重新拉取。
      if !visible, !isMenuPanelOpen { clearTransientCaches() }
    }
  }

  /// 释放明细类缓存（连接、日志、统计、命中步骤等），不保留大数组常驻内存。
  func clearTransientCaches() {
    if !connections.isEmpty { connections = [] }
    if connectionsError != nil { connectionsError = nil }
    if statistics != nil { statistics = nil }
    if statisticsError != nil { statisticsError = nil }
    if !liveRuleHits.isEmpty { liveRuleHits = [] }
  }

  func clearConnectionsCache() {
    if !connections.isEmpty { connections = [] }
    if connectionsError != nil { connectionsError = nil }
    if connectionsActiveCount != 0 { connectionsActiveCount = 0 }
    if connectionsClosedCount != 0 { connectionsClosedCount = 0 }
    if connectionsMatchedCount != 0 { connectionsMatchedCount = 0 }
    if connectionsPage != 0 { connectionsPage = 0 }
  }
  func clearStatisticsCache() { if statistics != nil { statistics = nil }; if statisticsError != nil { statisticsError = nil } }

  func setMenuPanelOpen(_ open: Bool) {
    if isMenuPanelOpen != open {
      isMenuPanelOpen = open
      // 打开面板立即刷新一次快照，避免开关/状态显示陈旧值；关闭时清掉菜单活跃连接采样，下次打开重新采集。
      if open { Task { await refreshSnapshot() } } else { clearMenuConnections() }
    }
  }

  private func refreshSnapshot() async {
    if let footprint = Self.currentPhysFootprint() { nativeFootprintBytes = footprint }
    do {
      let raw = try await vpn.snapshot(["omitConnections": true])
      guard let dictionary = raw as? [String: Any] else { return }
      let data = try JSONSerialization.data(withJSONObject: dictionary)
      let decoded = try JSONDecoder().decode(NativeCoreSnapshot.self, from: data)
      snapshot = decoded
      lastObservedAt = Date()
      if observationProblem != nil { observationProblem = nil }
    } catch {
      observationProblem = describe(error)
    }
  }

  @Published private(set) var observationProblem: String?

  private func refreshTodayTrafficIfNeeded() async {
    guard let profile = activeProfile else {
      todayTraffic = nil
      return
    }
    let now = Date()
    if trafficProfileId == profile.id, let fetched = trafficFetchedAt, now.timeIntervalSince(fetched) < 15 {
      return
    }
    trafficProfileId = profile.id
    trafficFetchedAt = now
    do {
      let raw = try await vpn.traffic("traffic.get", ["profileIds": [profile.id]])
      guard let dictionary = raw as? [String: Any] else { return }
      let data = try JSONSerialization.data(withJSONObject: dictionary)
      let result = try JSONDecoder().decode(NativeTrafficResult.self, from: data)
      let today = result.today ?? nodexTodayKey()
      let row = (result.rows ?? []).first { $0.date == today }
      todayTraffic = row.map { ($0.upload ?? 0) + ($0.download ?? 0) }
    } catch {
      // 流量统计失败不影响连接与速率显示，保留上一次读数。
    }
  }

  // MARK: - 本地配置

  /// 旧版本曾把 Flybit 账号会话写在共享客户端状态的 session 字段里；现在不再保存登录状态，启动时一并清除。
  private func scrubLegacySessionFromClientState() {
    guard var raw = try? store.read(clientStateKey) as? [String: Any], raw["session"] != nil else { return }
    raw.removeValue(forKey: "session")
    try? store.write(clientStateKey, value: raw)
  }

  private func loadProfiles() {
    do {
      guard let value = try store.read(clientStateKey), JSONSerialization.isValidJSONObject(value) else {
        profiles = []
        return
      }
      let data = try JSONSerialization.data(withJSONObject: value)
      let stored = try JSONDecoder().decode(NativeStoredClient.self, from: data)
      profiles = stored.profiles ?? []
      storedActiveProfileId = stored.activeProfileId ?? profiles.first?.id
    } catch {
      profiles = []
      problem = "读取本地订阅配置失败：\(describe(error))"
    }
  }

  private func loadDesktopNetworkPreferences() {
    do {
      if let raw = try store.read(desktopNetworkKey) as? [String: Any] {
        if let systemProxy = raw["systemProxy"] as? Bool { systemProxyPreference = systemProxy }
        if let tun = raw["tun"] as? Bool { tunPreference = tun }
      }
    } catch {
      // 读取失败时沿用 macOS 默认预选：系统代理开、虚拟网卡关。
    }
  }

  private func persistDesktopNetworkPreferences() {
    do {
      try store.write(desktopNetworkKey, value: ["version": 1, "systemProxy": systemProxyPreference, "tun": tunPreference])
    } catch {
      notify(.networkPreferenceSaveFailed, "保存网络开关偏好失败：\(describe(error))")
    }
  }

  /// 将当前机场写回旧客户端共用的持久化记录，保持两个版本对「当前配置」的认知一致。
  private func persistActiveProfile(_ id: String) {
    do {
      guard var raw = try store.read(clientStateKey) as? [String: Any] else { return }
      raw["activeProfileId"] = id
      try store.write(clientStateKey, value: raw)
    } catch {
      // 持久化失败不阻止本次切换，内存状态仍以本次选择为准。
    }
  }

  // MARK: - 派生状态

  var isRunning: Bool { snapshot?.state == "running" }
  var isChanging: Bool { snapshot?.state == "starting" || snapshot?.state == "stopping" }
  var state: String { snapshot?.state ?? "stopped" }
  var mode: String { snapshot?.mode ?? "rule" }
  var groups: [NativeProxyGroup] { snapshot?.groupList ?? [] }

  var activeProfile: NativeStoredProfile? {
    if let runningId = snapshot?.profileId, let running = profiles.first(where: { $0.id == runningId }) {
      return running
    }
    return profiles.first(where: { $0.id == storedActiveProfileId }) ?? profiles.first
  }

  var activeProfileId: String? { activeProfile?.id }
  var airportName: String { activeProfile?.name ?? "未选择配置" }

  /// 当前用于展示与选择的策略组：优先订阅提供的策略组，跳过内置 GLOBAL。
  var defaultGroup: NativeProxyGroup? {
    groups.first { ($0.source ?? "subscription") != "internal" && $0.name != "GLOBAL" }
      ?? groups.first { $0.name != "GLOBAL" }
      ?? groups.first
  }

  var selectionSummary: String {
    guard let profile = activeProfile else { return "未选择配置" }
    if mode == "direct" { return "\(profile.name) › 直连" }
    guard isRunning || !groups.isEmpty else { return "\(profile.name) › 未连接" }
    if mode == "global", let global = groups.first(where: { $0.name == "GLOBAL" }) {
      return "\(profile.name) › GLOBAL › \(global.displayedNow)"
    }
    guard let group = defaultGroup else { return "\(profile.name) › 无策略组" }
    return "\(profile.name) › \(group.name) › \(group.displayedNow)"
  }

  var statusText: String {
    if busy || isChanging { return "处理中…" }
    switch state {
    case "running": return "已连接"
    case "error": return "启动失败"
    default: return "未连接"
    }
  }

  /// mihomo 内核是否处于「连接」状态：内核正在运行，并且已打开系统代理或 TUN 模式之一接管流量；
  /// 内核停止、切换中，或运行中但系统代理与 TUN 都未开启时都算未连接。
  var kernelConnected: Bool {
    guard isRunning, !busy, !isChanging else { return false }
    return (snapshot?.systemProxy ?? false) || (snapshot?.tun ?? false)
  }

  var kernelStatusText: String {
    if busy || isChanging { return "处理中…" }
    if state == "error" { return "启动失败" }
    return kernelConnected ? "已连接" : "未连接"
  }

  /// 统一状态灯：菜单面板左上角与主窗口左下角「内核」灯共用同一套判断与颜色。
  /// - 处理中/切换中：橙灯
  /// - 启动失败或已停止代理：红灯（用户更正：停止连接时也亮红灯）
  /// - 运行中且出站模式为直连：绿灯
  /// - 运行中但系统代理与 TUN 都未开启（内核未接管流量）：红灯
  /// - 内核已连接：找不到所选节点为红灯；所选节点测速失败/超时为橙灯；正常为绿灯
  var connectionLight: CoreConnectionLight {
    if busy || isChanging { return .busy }
    if state == "error" { return .error }
    if !isRunning { return .error }
    if mode == "direct" { return .normal }
    guard kernelConnected else { return .error }
    guard let node = selectedStatusNodeName else { return .error }
    if Self.directLikeNodeNames.contains(node.uppercased()) { return .normal }
    if nodeIsUnreachable(node) { return .warning }
    return .normal
  }

  var connectionLightColor: Color {
    switch connectionLight {
    case .normal: return .green
    case .warning: return .orange
    case .error: return .red
    case .busy: return .orange
    }
  }

  var connectionLightText: String {
    switch connectionLight {
    case .normal: return "已连接"
    case .warning: return "节点异常"
    case .error: return "未连接"
    case .busy: return "处理中…"
    }
  }

  /// 直连/拒绝类内置出口，不需要真实节点连通性判断。
  private static let directLikeNodeNames: Set<String> = ["DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"]

  /// 当前决定流量出口的主策略组：全局模式看 GLOBAL，其余模式看默认策略组。
  private var statusPrimaryGroup: NativeProxyGroup? {
    if mode == "global", let global = groups.first(where: { $0.name == "GLOBAL" }) { return global }
    return defaultGroup
  }

  /// 从主策略组跟随当前选择（可能经过多层策略组）解析到最终节点名；没有有效选择时返回 nil。
  private var selectedStatusNodeName: String? {
    guard let group = statusPrimaryGroup else { return nil }
    var current = group.displayedNow.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !current.isEmpty, current != "—" else { return nil }
    var seen = Set<String>()
    for _ in 0..<12 {
      if seen.contains(current) { return nil }
      seen.insert(current)
      guard let nested = groups.first(where: { $0.name == current }) else { return current }
      let next = nested.displayedNow.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !next.isEmpty, next != "—", next != current else { return nil }
      current = next
    }
    return nil
  }

  /// 节点是否无法连通：内核快照标记测速失败，或本机最近一次测速结果为失败/超时。
  private func nodeIsUnreachable(_ name: String) -> Bool {
    if let node = snapshot?.nodes?.first(where: { $0.name == name }), node.delayStatus == "failed" { return true }
    if case .failed = latencyState(for: name) { return true }
    return false
  }

  var powerTitle: String { isRunning || state == "starting" ? "停止" : "启动" }

  var powerEnabled: Bool {
    if busy || isChanging { return false }
    if isRunning { return true }
    return activeProfile != nil
  }

  var canSwitchMode: Bool { !busy && !isChanging && snapshot != nil }

  /// 运行中显示内核实际状态；停止时显示下次连接会应用的偏好。
  var desktopSystemProxyEnabled: Bool { isRunning ? (snapshot?.systemProxy ?? false) : systemProxyPreference }
  var desktopTunEnabled: Bool { isRunning ? (snapshot?.tun ?? false) : tunPreference }
  /// 断开状态也允许拨动：此时只记录偏好，连接时自动生效；仅在操作进行中或内核切换中禁用。
  var canToggleDesktopNetwork: Bool { !busy && !isChanging }

  // MARK: - 文本

  var uploadRateText: String { isRunning ? nodexBytes(snapshot?.up ?? 0, suffix: "/s") : "—" }
  var downloadRateText: String { isRunning ? nodexBytes(snapshot?.down ?? 0, suffix: "/s") : "—" }
  /// 菜单面板里的「实时速率」一项同时展示上传与下载，共用一个显示开关。
  var rateSummaryText: String { "↑ \(uploadRateText)    ↓ \(downloadRateText)" }

  var todayTrafficText: String { todayTraffic.map { nodexBytes($0) } ?? "—" }

  var subscriptionUsageText: String {
    guard let profile = activeProfile else { return "—" }
    return usageDetail(for: profile) ?? "—"
  }

  /// 订阅/机场返回的用量与到期信息，仅展示已获取到的字段。
  func usageDetail(for profile: NativeStoredProfile) -> String? {
    var parts: [String] = []
    if let upload = profile.upload, let download = profile.download, upload >= 0, download >= 0 {
      parts.append("已用 \(nodexBytes(upload + download))")
    }
    if let total = profile.total, total > 0 {
      parts.append("总量 \(nodexBytes(total))")
    }
    if let expiry = nodexExpiry(profile.expire) {
      parts.append("到期 \(expiry)")
    }
    return parts.isEmpty ? nil : parts.joined(separator: " / ")
  }

  var policyGroupText: String {
    if mode == "direct" { return "直连（不使用策略组）" }
    if mode == "global", let global = groups.first(where: { $0.name == "GLOBAL" }), !global.displayedNow.isEmpty {
      return "GLOBAL → \(global.displayedNow)"
    }
    guard isRunning || !groups.isEmpty, let group = defaultGroup else { return "—" }
    return "\(group.name) → \(group.displayedNow)"
  }

  var activeConnectionsText: String {
    guard isRunning else { return "—" }
    return "\(snapshot?.recordCounts?.connections ?? 0)"
  }

  var localPortsText: String {
    guard isRunning, let ports = snapshot?.ports else { return "—" }
    var parts: [String] = []
    if let mixed = ports.mixed, mixed > 0 { parts.append("Mixed \(mixed)") }
    if let http = ports.http, http > 0 { parts.append("HTTP \(http)") }
    if let socks = ports.socks, socks > 0 { parts.append("SOCKS \(socks)") }
    return parts.isEmpty ? "—" : parts.joined(separator: " · ")
  }

  var memoryRuntimeText: String {
    guard isRunning, let snapshot else { return "—" }
    let memory = nativeFootprintBytes.map { nodexBytes(Int64($0)) } ?? nodexBytes(snapshot.memory)
    return "\(memory) / \(nodexElapsed(snapshot.startedAt))"
  }

  /// 一键复制的终端代理命令。仅在已连接且未开启 TUN 时可用。
  var terminalCommand: String? {
    guard isRunning, snapshot?.tun != true, let ports = snapshot?.ports else { return nil }
    let mixed = ports.mixed ?? 0
    let httpPort = (ports.http ?? 0) > 0 ? ports.http ?? 0 : mixed
    let socksPort = (ports.socks ?? 0) > 0 ? ports.socks ?? 0 : mixed
    guard httpPort > 0, socksPort > 0 else { return nil }
    return "export http_proxy=http://127.0.0.1:\(httpPort) https_proxy=http://127.0.0.1:\(httpPort) all_proxy=socks5://127.0.0.1:\(socksPort)"
  }

  var showsTerminalCommand: Bool { isRunning && snapshot?.tun != true }

  // MARK: - 命令

  /// 退出前记录本次会话是否处于连接状态；只有真正退出时调用，普通断开不触发自动恢复。
  func recordSessionStateForTermination(_ wasRunning: Bool) {
    UserDefaults.standard.set(wasRunning, forKey: resumeOnLaunchKey)
  }

  /// 下次启动时若上次是连接状态下退出，则按已保存的系统代理/TUN 偏好自动恢复连接。
  func resumeAfterRelaunchIfNeeded() async {
    guard shouldResumeAfterRelaunch else { return }
    shouldResumeAfterRelaunch = false
    guard !isRunning, let profile = activeProfile else { return }
    _ = await startCore(profile: profile, switching: false)
  }

  func togglePower() {
    guard powerEnabled else { return }
    Task {
      if isRunning { await stopCore() } else { await startCore(profile: activeProfile, switching: false) }
    }
  }

  @discardableResult
  private func startCore(profile: NativeStoredProfile?, switching: Bool, ruleHotOnly: Bool = false) async -> Bool {
    guard let profile else {
      notify(.miscBlocked, "请先在主窗口中导入或选择配置")
      return false
    }
    guard !busy else {
      notify(.miscBlocked, "正在处理其他操作，请稍后重试连接")
      return false
    }
    busy = true
    defer { busy = false }
    do {
      let switchingRunning = switching && (isRunning || isChanging)
      let hotRule = ruleHotOnly && switchingRunning && isRunning && !isChanging
      let ruleConfig = NativeCustomRuleConfig.applying(customRules: customRules, to: profile.config)
      let chainCompiled = NativeProxyChainCompiler.compile(
        chains: proxyChainsByProfile[profile.id] ?? [], ownerProfileId: profile.id,
        profiles: profiles, chainsByProfile: proxyChainsByProfile, config: ruleConfig
      )
      chainCompileIssues = chainCompiled.failures
      let effectiveConfig = chainCompiled.config
      var payload: [String: Any] = [
        "config": effectiveConfig,
        "revision": profile.revision,
        "profileId": profile.id,
      ]
      let savedSelections = offlineSelections[profile.id] ?? [:]
      if !savedSelections.isEmpty { payload["selections"] = savedSelections }
      let disabledIndices = Array(disabledRulesByProfile[profile.id] ?? []).sorted()
      if !disabledIndices.isEmpty { payload["disabledRuleIndices"] = disabledIndices }
      if hotRule {
        // 仅规则变化：让内核走 refreshRoutingLocked 原地替换规则集，保留监听与现有 TCP 连接。
        payload["refreshRevision"] = snapshot?.revision ?? profile.revision
        payload["ruleHotOnly"] = true
      } else if switchingRunning {
        payload["confirmReconnect"] = true
        payload["switchProfile"] = true
      }
      var didFallbackToFullSwitch = false
      // 若旧的停用序号与当前最终规则不再对齐（例如订阅规则顺序变化），清空本机停用记录后重试一次。
      func sendStart(_ payload: [String: Any], allowDisabledRetry: Bool) async throws {
        do {
          _ = try await vpn.start(payload)
        } catch {
          let message = describe(error)
          if !allowDisabledRetry, !disabledIndices.isEmpty, message.contains("规则") || message.contains("rule") {
            disabledRulesByProfile.removeValue(forKey: profile.id)
            persistDisabledRules()
            var retry = payload
            retry.removeValue(forKey: "disabledRuleIndices")
            _ = try await vpn.start(retry)
          } else {
            throw error
          }
        }
      }
      do {
        try await sendStart(payload, allowDisabledRetry: false)
      } catch {
        guard hotRule, !didFallbackToFullSwitch else { throw error }
        // 规则热更新不可用（例如同时有其它配置差异）时，回退到完整热切换，避免规则未生效。
        didFallbackToFullSwitch = true
        payload.removeValue(forKey: "refreshRevision")
        payload["confirmReconnect"] = true
        payload["switchProfile"] = true
        try await sendStart(payload, allowDisabledRetry: true)
      }
      await refreshSnapshot()
      trafficFetchedAt = nil
      if hotRule, !didFallbackToFullSwitch {
        await refreshRules()
      } else {
        await applyDesktopNetworkPreferences()
      }
      return isRunning && snapshot?.profileId == profile.id
    } catch {
      notify(.startFailed, "启动失败：\(describe(error))")
      await refreshSnapshot()
      return false
    }
  }

  private func stopCore() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      _ = try await vpn.stop()
      await refreshSnapshot()
      clearTransientCaches()
    } catch {
      notify(.stopFailed, "停止失败：\(describe(error))")
    }
  }

  func setMode(_ mode: String) {
    guard canSwitchMode else { return }
    Task {
      busy = true
      defer { busy = false }
      do {
        var payload: [String: Any] = ["mode": mode]
        if let revision = snapshot?.revision, !revision.isEmpty { payload["expectedRevision"] = revision }
        if isRunning, let instance = snapshot?.instanceId, !instance.isEmpty { payload["expectedInstanceId"] = instance }
        if let profile = snapshot?.profileId, !profile.isEmpty { payload["expectedProfileId"] = profile }
        _ = try await vpn.request("core.mode", payload)
        await refreshSnapshot()
      } catch {
        notify(.modeSwitchFailed, "切换出站模式失败：\(describe(error))")
        await refreshSnapshot()
      }
    }
  }

  func selectNode(group: String, node: String) {
    guard mode != "direct" else {
      notify(.directModeBlocked, "当前为直连模式，不使用策略组；请先切换到规则或全局模式")
      return
    }
    guard !busy else { return }
    Task {
      busy = true
      defer { busy = false }
      do {
        var payload: [String: Any] = ["group": group, "name": node]
        if let revision = snapshot?.revision, !revision.isEmpty { payload["expectedRevision"] = revision }
        if let instance = snapshot?.instanceId, !instance.isEmpty { payload["expectedInstanceId"] = instance }
        if let profile = snapshot?.profileId, !profile.isEmpty { payload["expectedProfileId"] = profile }
        _ = try await vpn.request("core.select", payload)
        await refreshSnapshot()
        if let profileId = snapshot?.profileId ?? activeProfileId {
          rememberLiveSelection(profileId: profileId, group: group, node: node)
        }
        logEvent("已切换到 \(node)")
      } catch {
        notify(.nodeSwitchFailed, "切换节点失败：\(describe(error))")
        await refreshSnapshot()
      }
    }
  }

  /// 在三级菜单的第一级选择其他机场：更新当前配置并按需要重启内核，让拓扑跟随新机场。
  func activateProfile(_ id: String) {
    guard !autoUpdateRunning else { notify(.refreshBlocked, "正在更新订阅，请稍后再切换配置"); return }
    guard !busy, let profile = profiles.first(where: { $0.id == id }) else { return }
    if activeProfileId == id, isRunning { return }
    storedActiveProfileId = id
    persistActiveProfile(id)
    trafficFetchedAt = nil
    offlinePreviewKey = nil
    offlinePreview = nil
    ensureOfflinePreview()
    Task {
      await startCore(profile: profile, switching: true)
    }
  }

  func setSystemProxy(_ enabled: Bool) {
    Task { await applyDesktopSwitch(systemProxy: true, enabled: enabled) }
  }

  func setTun(_ enabled: Bool) {
    Task { await applyDesktopSwitch(systemProxy: false, enabled: enabled) }
  }

  /// 启动内核后按偏好恢复系统代理与虚拟网卡；失败时保留已启动的本地代理并明确提示。
  private func applyDesktopNetworkPreferences() async {
    guard isRunning else { return }
    let targets: [(systemProxy: Bool, enabled: Bool)] = [
      (true, systemProxyPreference),
      (false, tunPreference),
    ]
    var failures: [String] = []
    for target in targets {
      let actual = target.systemProxy ? (snapshot?.systemProxy ?? false) : (snapshot?.tun ?? false)
      if actual == target.enabled { continue }
      let title = target.systemProxy ? "系统代理" : "TUN 模式"
      do {
        _ = try await vpn.request(target.systemProxy ? "core.systemProxy" : "core.tun", ["enabled": target.enabled])
        await refreshSnapshot()
        let confirmed = target.systemProxy ? (snapshot?.systemProxy ?? false) : (snapshot?.tun ?? false)
        if confirmed != target.enabled { failures.append("\(title)未确认生效") }
      } catch {
        failures.append("\(title)：\(friendlyNetworkError(describe(error)))")
        await refreshSnapshot()
      }
    }
    if !failures.isEmpty {
      notify(.connectedWithWarnings, "已连接，但" + failures.joined(separator: "；"))
    }
  }

  private func applyDesktopSwitch(systemProxy: Bool, enabled: Bool) async {
    guard !busy, !isChanging else { return }
    let title = systemProxy ? "系统代理" : "TUN 模式"
    busy = true
    defer { busy = false }
    if isRunning {
      do {
        _ = try await vpn.request(systemProxy ? "core.systemProxy" : "core.tun", ["enabled": enabled])
        await refreshSnapshot()
        let confirmed = systemProxy ? (snapshot?.systemProxy ?? false) : (snapshot?.tun ?? false)
        guard confirmed == enabled else {
          notify(.networkSwitchPending, "\(title)未确认生效，请查看内核错误后重试")
          return
        }
        saveDesktopPreference(systemProxy: systemProxy, enabled: enabled)
        logEvent("\(title)已\(enabled ? "开启" : "关闭")")
      } catch {
        notify(.networkSwitchFailed, "\(title)\(enabled ? "开启" : "关闭")失败：\(friendlyNetworkError(describe(error)))")
        await refreshSnapshot()
      }
    } else {
      saveDesktopPreference(systemProxy: systemProxy, enabled: enabled)
      logEvent("\(title)已设为：连接时\(enabled ? "自动开启" : "不开启")")
    }
  }

  private func friendlyNetworkError(_ raw: String) -> String {
    if raw.contains("签名") || raw.contains("证书") || raw.contains("助手") || raw.contains("signature") || raw.contains("helper") {
      return raw + "（请确认已在管理员弹窗授权安装助手，并在 系统设置 → 通用 → 登录项与扩展 中允许 Bix 后台运行；也可先使用「复制终端代理命令」）"
    }
    return raw
  }

  private func saveDesktopPreference(systemProxy: Bool, enabled: Bool) {
    if systemProxy { systemProxyPreference = enabled } else { tunPreference = enabled }
    persistDesktopNetworkPreferences()
  }

  // MARK: - 订阅导入、刷新与自动连接（纯原生实现，不改共享代码）

  /// 下载订阅链接并导入为新配置，或更新已有配置；写回旧客户端共用的持久化记录后重新加载。
  /// - editProfileId：手动编辑那一条（可改名称与链接，来源与账号绑定不变）。
  /// - targetProfileId：定向更新那一条（刷新、自动更新、重新获取、重置获取），来源与账号绑定不变。
  /// - account：账号登录导入时的绑定信息（站点 + 账号 id）。同一账号已绑定过订阅则更新它；否则按链接匹配，
  ///   命中别的账号的账号订阅时保留原绑定、只同步配置；都没命中则新增。手动导入链接命中账号订阅时同样保留其来源与绑定。
  func importSubscription(urlString: String, suggestedName: String?, kind: String, activate: Bool = true, editProfileId: String? = nil, targetProfileId: String? = nil, account: AccountBinding? = nil, nameIsUserChosen: Bool = false) async throws -> SubscriptionImportResult {
    let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
      throw SubscriptionImportError(message: "请输入有效的 http/https 订阅链接", isSyncFailure: false)
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    request.setValue("clash.meta", forHTTPHeaderField: "User-Agent")
    request.setValue("application/yaml, text/yaml, text/plain, */*", forHTTPHeaderField: "Accept")
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await URLSession.shared.data(for: request)
    } catch {
      throw SubscriptionImportError(message: "下载订阅失败：\(error.localizedDescription)")
    }
    guard let http = response as? HTTPURLResponse else {
      throw SubscriptionImportError(message: "下载订阅失败：服务器没有返回有效响应")
    }
    guard (200..<300).contains(http.statusCode) else {
      throw SubscriptionImportError(message: "下载订阅失败：服务器返回 HTTP \(http.statusCode)")
    }
    guard let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw SubscriptionImportError(message: "下载订阅失败：返回内容为空或不是文本配置")
    }

    let metadata = Self.subscriptionMetadata(headers: http)
    var raw: [String: Any]
    do {
      guard let stored = try store.read(clientStateKey) as? [String: Any] else {
        throw SubscriptionImportError(message: "未找到客户端配置存储，无法导入订阅", isSyncFailure: false)
      }
      raw = stored
    } catch let error as SubscriptionImportError {
      throw error
    } catch {
      throw SubscriptionImportError(message: "读取本地配置失败：\(error.localizedDescription)", isSyncFailure: false)
    }

    let now = Self.isoNow()
    let revision = "revision-\(UUID().uuidString.lowercased())"
    let canonical = url.absoluteString
    let resolvedURL = http.url?.absoluteString ?? canonical
    let normalizedCanonical = Self.normalizedSubscriptionURL(canonical) ?? canonical
    let normalizedResolved = Self.normalizedSubscriptionURL(resolvedURL) ?? resolvedURL
    var profilesRaw = raw["profiles"] as? [[String: Any]] ?? []
    // 同一订阅忽略 format 参数/重定向最终地址差异（两端都归一化互比）。
    let matchesSubscriptionURL: ([String: Any]) -> Bool = { item in
      guard let itemURL = item["url"] as? String else { return false }
      if itemURL == canonical || itemURL == trimmed || itemURL == resolvedURL { return true }
      let normalizedItemURL = Self.normalizedSubscriptionURL(itemURL) ?? itemURL
      if normalizedItemURL == normalizedCanonical || normalizedItemURL == normalizedResolved { return true }
      if let storedResolved = item["nativeResolvedUrl"] as? String {
        let normalizedStored = Self.normalizedSubscriptionURL(storedResolved) ?? storedResolved
        if normalizedStored == normalizedCanonical || normalizedStored == normalizedResolved { return true }
      }
      return false
    }
    let indexOfProfile: (String) -> Int? = { id in profilesRaw.firstIndex { ($0["id"] as? String) == id } }
    let kindOf: (Int) -> String = { profilesRaw[$0]["kind"] as? String ?? "subscription" }
    let accountKeyOf: (Int) -> String? = { profilesRaw[$0]["accountKey"] as? String }

    var existingIndex: Int?
    // 命中已有账号订阅：只同步配置，保留它原来的来源与账号绑定。
    var keepsExistingBinding = false
    if let editProfileId {
      // 手动编辑：只改这一条（账号订阅同样可改名称与链接，来源与账号绑定不变）。
      guard let index = indexOfProfile(editProfileId) else {
        throw SubscriptionImportError(message: "要编辑的订阅已不存在", isSyncFailure: false)
      }
      // 编辑时检查新链接是否已被其他订阅使用，避免悄悄合并或产生重复。
      for (other, item) in profilesRaw.enumerated() where other != index {
        let candidates = [item["url"] as? String, item["nativeResolvedUrl"] as? String].compactMap { $0 }
        for candidate in candidates {
          let normalized = Self.normalizedSubscriptionURL(candidate) ?? candidate
          if normalized == normalizedCanonical || normalized == normalizedResolved {
            let otherName = (item["name"] as? String) ?? "其他订阅"
            throw SubscriptionImportError(message: "该订阅链接已被「\(otherName)」使用，请直接编辑或刷新那个订阅", isSyncFailure: false)
          }
        }
      }
      existingIndex = index
    } else if let targetProfileId {
      // 定向更新（刷新、自动更新、重新获取、重置获取）：只更新这一条，来源与账号绑定不变。
      guard let index = indexOfProfile(targetProfileId) else {
        throw SubscriptionImportError(message: "要更新的订阅已不存在", isSyncFailure: false)
      }
      if let account, let bound = accountKeyOf(index), bound != account.key {
        let boundName = (profilesRaw[index]["accountName"] as? String) ?? bound
        let profileName = (profilesRaw[index]["name"] as? String) ?? "该订阅"
        throw SubscriptionImportError(message: "无法更新订阅「\(profileName)」：它绑定的是账号「\(boundName)」，当前登录的是账号「\(account.label)」，已取消操作", isSyncFailure: false)
      }
      existingIndex = index
    } else if kind == "fboard", let account {
      // 账号登录导入：同一账号已绑定过订阅 → 更新那一条（即使链接变了）；
      // 否则按链接匹配：命中别的账号的账号订阅 → 保留原绑定、只同步配置；命中链接订阅 → 转为账号订阅并绑定；都没命中 → 新增。
      if let boundIndex = profilesRaw.firstIndex(where: { ($0["accountKey"] as? String) == account.key }) {
        existingIndex = boundIndex
      } else if let urlIndex = profilesRaw.firstIndex(where: matchesSubscriptionURL) {
        existingIndex = urlIndex
        if kindOf(urlIndex) == "fboard", accountKeyOf(urlIndex) != nil { keepsExistingBinding = true }
      }
    } else {
      // 手动导入订阅链接：按添加顺序命中第一条同链接订阅；命中账号订阅时保留它的来源与绑定，只同步配置。
      let urlIndex = profilesRaw.firstIndex(where: matchesSubscriptionURL)
      existingIndex = urlIndex
      if let urlIndex, kindOf(urlIndex) == "fboard" { keepsExistingBinding = true }
    }

    let targetId: String
    if let index = existingIndex {
      var item = profilesRaw[index]
      targetId = (item["id"] as? String) ?? "profile-\(UUID().uuidString.lowercased())"
      item["id"] = targetId
      if editProfileId != nil {
        // 手动编辑：保持同一订阅 id，更新名称（若有改动）与链接；来源与账号绑定不变。
        let oldName = (item["name"] as? String) ?? ""
        if let newName = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !newName.isEmpty {
          let limited = String(newName.prefix(80))
          if limited != oldName { item["name"] = limited; item["nameEdited"] = true }
        }
        item["url"] = canonical
      } else if !keepsExistingBinding {
        item["url"] = canonical
        item["kind"] = kind
        if let account {
          item["accountKey"] = account.key
          item["accountName"] = account.name
          item["accountSite"] = account.site
        }
      }
      item["nativeResolvedUrl"] = resolvedURL
      item["config"] = text
      item["revision"] = revision
      item["updatedAt"] = now
      item.removeValue(forKey: "error")
      Self.applyMetadata(metadata, to: &item)
      if editProfileId == nil, targetProfileId == nil, !keepsExistingBinding,
         let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !suggested.isEmpty,
         (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
        // 已有名称一律保留（无论来自用户手动填写、自动命名还是链接订阅）；只有原本没有名称时才使用建议名称。
        // 想改名请走编辑弹窗（editProfileId 分支）。
        item["name"] = String(suggested.prefix(80))
        if nameIsUserChosen { item["nameEdited"] = true }
      }
      profilesRaw[index] = item
    } else {
      targetId = "profile-\(UUID().uuidString.lowercased())"
      let fallbackName = URL(string: canonical)?.host ?? "订阅"
      let name = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        ? suggestedName!.trimmingCharacters(in: .whitespacesAndNewlines)
        : (metadata.name ?? fallbackName)
      var item: [String: Any] = [
        "id": targetId, "name": name, "kind": kind, "url": canonical,
        "config": text, "revision": revision, "createdAt": now, "updatedAt": now,
        "nativeResolvedUrl": resolvedURL,
      ]
      if let account {
        item["accountKey"] = account.key
        item["accountName"] = account.name
        item["accountSite"] = account.site
      }
      if nameIsUserChosen, let suggested = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !suggested.isEmpty {
        item["name"] = String(suggested.prefix(80))
        item["nameEdited"] = true
      }
      Self.applyMetadata(metadata, to: &item)
      profilesRaw.append(item)
    }

    raw["profiles"] = profilesRaw
    if activate { raw["activeProfileId"] = targetId }
    if disabledRulesByProfile[targetId] != nil {
      disabledRulesByProfile.removeValue(forKey: targetId)
      persistDisabledRules()
    }
    if var pending = raw["pendingCandidates"] as? [String: Any] {
      pending.removeValue(forKey: targetId)
      raw["pendingCandidates"] = pending
    }
    if var selections = raw["profileSelections"] as? [String: Any] {
      if kind == "fboard", account != nil, !keepsExistingBinding { selections.removeValue(forKey: targetId); raw["profileSelections"] = selections }
    }
    do {
      try store.write(clientStateKey, value: raw)
    } catch {
      throw SubscriptionImportError(message: "保存订阅失败：\(error.localizedDescription)", isSyncFailure: false)
    }
    loadProfiles()
    offlinePreviewKey = nil
    offlinePreview = nil
    configRulesKey = nil
    configRules = []
    ensureOfflinePreview()
    ensureConfigRules()
    trafficFetchedAt = nil
    guard let imported = profiles.first(where: { $0.id == targetId }) else {
      throw SubscriptionImportError(message: "订阅已保存但无法重新读取", isSyncFailure: false)
    }
    clearProfileSyncFailure(targetId)
    return SubscriptionImportResult(profile: imported, created: existingIndex == nil, keptExistingBinding: keepsExistingBinding)
  }

  /// 导入本地 YAML 配置为新配置并设为当前（不自动连接）。
  func addLocalConfig(name: String, config: String) {
    guard !autoUpdateRunning else { notify(.importBlocked, "正在更新订阅，请稍后再导入本地配置"); return }
    guard !busy else { notify(.importBlocked, "正在处理其他操作，请稍后再导入本地配置"); return }
    let text = config.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      notify(.importBlocked, "本地配置文件为空，无法导入")
      return
    }
    do {
      guard var raw = try store.read(clientStateKey) as? [String: Any] else {
        notify(.importBlocked, "未找到客户端配置存储，无法导入本地配置")
        return
      }
      var profilesRaw = raw["profiles"] as? [[String: Any]] ?? []
      let id = "profile-\(UUID().uuidString.lowercased())"
      let now = Self.isoNow()
      let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
      let displayName = trimmedName.isEmpty ? "本地配置" : String(trimmedName.prefix(80))
      profilesRaw.append([
        "id": id, "name": displayName, "kind": "file", "config": config,
        "revision": "revision-\(UUID().uuidString.lowercased())", "createdAt": now, "updatedAt": now,
      ])
      raw["profiles"] = profilesRaw
      raw["activeProfileId"] = id
      try store.write(clientStateKey, value: raw)
      loadProfiles()
      storedActiveProfileId = id
      offlinePreviewKey = nil
      offlinePreview = nil
      configRulesKey = nil
      configRules = []
      ensureOfflinePreview()
      ensureConfigRules()
      trafficFetchedAt = nil
      logEvent("已导入本地配置并设为当前：\(displayName)（不会自动连接，需要连接请启动）")
    } catch {
      notify(.importFailed, "导入本地配置失败：\(error.localizedDescription)")
    }
  }

  @discardableResult
  private func renameProfileInStorage(id: String, newName: String, markEdited: Bool = true) -> NativeStoredProfile? {
    do {
      guard var raw = try store.read(clientStateKey) as? [String: Any],
            var profilesRaw = raw["profiles"] as? [[String: Any]],
            let index = profilesRaw.firstIndex(where: { ($0["id"] as? String) == id }) else { return nil }
      profilesRaw[index]["name"] = String(newName.prefix(80))
      if markEdited { profilesRaw[index]["nameEdited"] = true }
      raw["profiles"] = profilesRaw
      try store.write(clientStateKey, value: raw)
      loadProfiles()
      return profiles.first(where: { $0.id == id })
    } catch {
      return nil
    }
  }

  /// 删除本机保存的配置；若它正在运行则先停止内核，再移除并回退到剩余的第一份配置。
  func deleteProfile(_ id: String) {
    guard !autoUpdateRunning else { notify(.importBlocked, "正在更新订阅，请稍后再删除配置"); return }
    guard let target = profiles.first(where: { $0.id == id }) else { return }
    let deletingActive = (snapshot?.profileId == id) || (storedActiveProfileId == id) || isRunning == false && activeProfileId == id
    Task {
      if isRunning, snapshot?.profileId == id || storedActiveProfileId == id {
        await stopCore()
      }
      do {
        // 删除订阅只移除本地配置/链接；历史流量统计、用户级自定义规则等用户数据保留。
        if archivedProfiles[id] == nil {
          archivedProfiles[id] = target.name
          persistArchivedProfiles()
        }
        guard var raw = try store.read(clientStateKey) as? [String: Any] else { return }
        var profilesRaw = raw["profiles"] as? [[String: Any]] ?? []
        profilesRaw.removeAll { ($0["id"] as? String) == id }
        raw["profiles"] = profilesRaw
        let nextId = profilesRaw.first?["id"] as? String
        // 删除非当前订阅时不要改动 activeProfileId，避免后台正在使用的配置被悄悄切走。
        if deletingActive || (raw["activeProfileId"] as? String) == id { raw["activeProfileId"] = nextId ?? NSNull() }
        if var pending = raw["pendingCandidates"] as? [String: Any] { pending.removeValue(forKey: id); raw["pendingCandidates"] = pending }
        if var selections = raw["profileSelections"] as? [String: Any] { selections.removeValue(forKey: id); raw["profileSelections"] = selections }
        try store.write(clientStateKey, value: raw)
        offlineSelections.removeValue(forKey: id)
        persistOfflineSelections()
        disabledRulesByProfile.removeValue(forKey: id)
        persistDisabledRules()
        proxyChainsByProfile.removeValue(forKey: id)
        persistProxyChains()
        if nodeLatenciesByProfile.removeValue(forKey: id) != nil { persistNodeLatencies() }
        if autoUpdateLastByProfile.removeValue(forKey: id) != nil { saveAutoUpdateLastByProfile() }
        clearProfileSyncFailure(id)
        loadProfiles()
        offlinePreviewKey = nil
        offlinePreview = nil
        ensureOfflinePreview()
        trafficFetchedAt = nil
        logEvent("已删除配置：\(target.name)")
      } catch {
        notify(.deleteFailed, "删除配置失败：\(error.localizedDescription)")
      }
    }
  }

  /// 刷新已有订阅：重新下载它保存的订阅链接并更新配置（账号订阅同样直接按链接同步，不再请求账号接口）；正在使用则重连，否则只更新保存内容。
  func refreshProfile(_ id: String) async {
    guard let profile = profiles.first(where: { $0.id == id }) else { return }
    guard refreshingProfileId == nil else { notify(.refreshBlocked, "正在刷新其他订阅，请稍后再试"); return }
    guard (profile.url ?? "").isEmpty == false else {
      notify(.refreshBlocked, "这是本地配置，没有可在线刷新的订阅链接")
      return
    }
    guard !autoUpdateRunning else { notify(.refreshBlocked, "正在更新订阅，请稍后再手动刷新"); return }
    guard !busy else { notify(.refreshBlocked, "正在处理其他操作，请稍后再刷新订阅"); return }
    refreshingProfileId = id
    defer { refreshingProfileId = nil }
    do {
      // 网络等待期间订阅可能已被删除：直接取消，避免以新 UUID 把它复活。
      guard profiles.contains(where: { $0.id == id }) else { notify(.refreshBlocked, "该订阅已被删除，已取消刷新"); return }
      // 刷新永远不改当前选择；只有该配置此刻仍在运行中，才在完成后用新配置重连。
      let result = try await importSubscription(urlString: profile.url ?? "", suggestedName: nil, kind: profile.kind ?? "subscription", activate: false, targetProfileId: id)
      let updated = result.profile
      let stillRunningThis = isRunning && snapshot?.profileId == updated.id && activeProfileId == updated.id
      if stillRunningThis {
        let restarted = await applyImportedProfile(updated.id)
        logEvent(restarted ? "已刷新订阅「\(updated.name)」并重连" : "已刷新订阅「\(updated.name)」，但重连未成功；请查看错误提示", level: restarted ? "info" : "warning")
      } else {
        logEvent("已刷新订阅「\(updated.name)」")
      }
    } catch {
      recordSyncFailureIfNeeded(id, error: error)
      logEvent("刷新订阅「\(profile.name)」失败：\(error.localizedDescription)", level: "warning")
    }
  }

  /// 编辑订阅：链接类与账号类都可改名称与链接（重新下载成功才替换，失败保持旧配置；账号订阅保留账号绑定）；本地文件只改名称。
  @discardableResult
  func editSubscriptionProfile(id: String, name: String, newURL: String) async throws -> NativeStoredProfile {
    guard let existing = profiles.first(where: { $0.id == id }) else {
      throw SubscriptionImportError(message: "要编辑的订阅已不存在")
    }
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else { throw SubscriptionImportError(message: "订阅名称不能为空") }
    guard trimmedName.count <= 80 else { throw SubscriptionImportError(message: "订阅名称不能超过 80 个字符") }
    guard !trimmedName.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
      throw SubscriptionImportError(message: "订阅名称不能包含控制字符")
    }
    let source = ProfileSource(kind: existing.kind)
    if source == .localFile {
      guard let updated = renameProfileInStorage(id: id, newName: trimmedName) else {
        throw SubscriptionImportError(message: "保存本地配置名称失败")
      }
      return updated
    }
    let trimmedURL = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmedURL), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil, url.user == nil, url.password == nil else {
      throw SubscriptionImportError(message: "请输入有效的 http/https 订阅链接")
    }
    // 只把文本完全一致的链接视为未修改；format 参数等归一化差异也算用户改了链接，必须保存并重新下载，
    // 否则例如把账号订阅链接里的 format 参数去掉后再保存会被静默丢弃。
    let oldURL = (existing.url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let newNormalized = Self.normalizedSubscriptionURL(trimmedURL) ?? trimmedURL
    if oldURL == trimmedURL {
      // 仅改名称：不需要重新下载。
      if trimmedName == existing.name { return existing }
      guard let updated = renameProfileInStorage(id: id, newName: trimmedName, markEdited: true) else {
        throw SubscriptionImportError(message: "保存订阅名称失败")
      }
      logEvent("已保存订阅「\(updated.name)」")
      return updated
    }
    guard !autoUpdateRunning else { throw SubscriptionImportError(message: "正在更新订阅，请稍后再编辑") }
    guard !busy else { throw SubscriptionImportError(message: "正在处理其他操作，请稍后再编辑") }
    for other in profiles where other.id != id {
      guard let otherURL = other.url, !otherURL.isEmpty else { continue }
      let normalized = Self.normalizedSubscriptionURL(otherURL) ?? otherURL
      if normalized == newNormalized {
        throw SubscriptionImportError(message: "该订阅链接已被「\(other.name)」使用，请直接编辑或刷新那个订阅")
      }
    }
    busy = true
    refreshingProfileId = id
    let updated: NativeStoredProfile
    do {
      updated = try await importSubscription(urlString: trimmedURL, suggestedName: trimmedName, kind: existing.kind ?? "subscription", activate: false, editProfileId: id).profile
    } catch {
      busy = false
      refreshingProfileId = nil
      // 已绑定账号的订阅允许先保存新链接，即使当下下载失败：旧配置保留，卡片标记同步失败，
      // 之后可直接重新获取或用账号重置订阅链接。参数/链接冲突类错误仍照常拒绝。
      let isValidationError = (error as? SubscriptionImportError)?.isSyncFailure == false
      if source == .flybit, !isValidationError,
         let saved = saveAccountSubscriptionLink(id: id, name: trimmedName, newURL: trimmedURL, reason: describe(error)) {
        logEvent("已保存订阅「\(saved.name)」的新链接，但下载失败：\(describe(error))；可稍后重新获取订阅链接", level: "warning")
        return saved
      }
      recordSyncFailureIfNeeded(id, error: error)
      throw error
    }
    // 下载/写入完成即释放 busy，随后如果该订阅仍在运行才允许真正重连。
    busy = false
    refreshingProfileId = nil
    let stillRunningThis = isRunning && snapshot?.profileId == updated.id && activeProfileId == updated.id
    if stillRunningThis {
      let restarted = await applyImportedProfile(updated.id)
      logEvent(restarted ? "已保存订阅「\(updated.name)」并重连" : "已保存订阅「\(updated.name)」，但重连未成功；请查看错误提示", level: restarted ? "info" : "warning")
    } else {
      logEvent("已保存订阅「\(updated.name)」")
    }
    return updated
  }

  /// 已绑定账号的订阅编辑链接时下载失败：仍保存新链接与名称（旧配置、绑定、位置保留），并记录同步失败原因。
  @discardableResult
  private func saveAccountSubscriptionLink(id: String, name: String, newURL: String, reason: String) -> NativeStoredProfile? {
    do {
      guard var raw = try store.read(clientStateKey) as? [String: Any],
            var profilesRaw = raw["profiles"] as? [[String: Any]],
            let index = profilesRaw.firstIndex(where: { ($0["id"] as? String) == id }) else { return nil }
      var item = profilesRaw[index]
      item["url"] = newURL
      item.removeValue(forKey: "nativeResolvedUrl")
      let oldName = (item["name"] as? String) ?? ""
      if !name.isEmpty, name != oldName { item["name"] = String(name.prefix(80)); item["nameEdited"] = true }
      profilesRaw[index] = item
      raw["profiles"] = profilesRaw
      try store.write(clientStateKey, value: raw)
      loadProfiles()
      recordProfileSyncFailure(id, message: reason)
      return profiles.first(where: { $0.id == id })
    } catch {
      return nil
    }
  }

  /// 将刚导入/刷新的配置设为当前配置并重新连接；返回值以真实启动结果为准，busy/启动失败返回 false。
  @discardableResult
  func applyImportedProfile(_ id: String) async -> Bool {
    guard let profile = profiles.first(where: { $0.id == id }) else { return false }
    storedActiveProfileId = id
    persistActiveProfile(id)
    offlinePreviewKey = nil
    offlinePreview = nil
    configRulesKey = nil
    configRules = []
    ensureOfflinePreview()
    ensureConfigRules()
    trafficFetchedAt = nil
    return await startCore(profile: profile, switching: true)
  }

  private static func isoNow() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: Date())
  }

    /// 订阅内容被替换后，若它正是当前正在运行的配置则用新配置重连；否则不动当前连接。返回是否重连成功。
  func reconnectIfRunning(_ id: String) async -> Bool {
    guard isRunning, snapshot?.profileId == id, activeProfileId == id, profiles.contains(where: { $0.id == id }) else { return false }
    return await applyImportedProfile(id)
  }

private struct ImportedMetadata {
    var name: String?
    var upload: Int64?
    var download: Int64?
    var total: Int64?
    var expire: Int64?
    var homepage: String?
    var apiType: String?
    var apiUrl: String?
  }

  private static func applyMetadata(_ metadata: ImportedMetadata, to item: inout [String: Any]) {
    if let name = metadata.name, !name.isEmpty, (item["name"] as? String)?.isEmpty != false { item["name"] = name }
    if let upload = metadata.upload { item["upload"] = upload }
    if let download = metadata.download { item["download"] = download }
    if let total = metadata.total { item["total"] = total }
    if let expire = metadata.expire { item["expire"] = expire }
    if let homepage = metadata.homepage { item["homepage"] = homepage }
    if let apiType = metadata.apiType { item["apiType"] = apiType }
    if let apiUrl = metadata.apiUrl { item["apiUrl"] = apiUrl }
  }

  private static func subscriptionMetadata(headers: HTTPURLResponse) -> ImportedMetadata {
    var result = ImportedMetadata()
    if let userinfo = headers.value(forHTTPHeaderField: "subscription-userinfo") {
      for fragment in userinfo.split(separator: ";") {
        let parts = fragment.split(separator: "=", maxSplits: 1)
        guard parts.count == 2 else { continue }
        let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
        let rawValue = parts[1].trimmingCharacters(in: .whitespaces)
        guard let number = Double(rawValue), number.isFinite, number >= 0 else { continue }
        let value = Int64(number)
        switch key {
        case "upload": result.upload = value
        case "download": result.download = value
        case "total": result.total = value
        case "expire": result.expire = value
        default: break
        }
      }
    }
    if let disposition = headers.value(forHTTPHeaderField: "content-disposition") {
      result.name = Self.headerName(disposition)
    }
    if result.name == nil, let title = headers.value(forHTTPHeaderField: "profile-title") {
      var decoded = title
      if title.hasPrefix("base64:"), let data = Data(base64Encoded: String(title.dropFirst(7))) {
        decoded = String(data: data, encoding: .utf8) ?? ""
      }
      let cleaned = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
      if !cleaned.isEmpty { result.name = cleaned }
    }
    if let homepage = headers.value(forHTTPHeaderField: "profile-web-page-url"),
       let url = URL(string: homepage), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil, url.user == nil {
      result.homepage = url.absoluteString
    }
    if headers.value(forHTTPHeaderField: "api-type")?.trimmingCharacters(in: .whitespaces).lowercased() == "fboard" {
      result.apiType = "fboard"
      if let api = headers.value(forHTTPHeaderField: "api-url")?.trimmingCharacters(in: .whitespaces),
         var components = URLComponents(string: api), let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
         let host = components.host, !host.isEmpty, components.user == nil, components.password == nil, components.query == nil, components.fragment == nil {
        while components.path.hasSuffix("/") { components.path.removeLast() }
        result.apiUrl = components.string ?? api
      }
    }
    return result
  }

  /// 订阅地址归一键：去掉 format 查询参数并排序其余查询项，用于识别「同一订阅的不同格式链接」。
  static func normalizedSubscriptionURL(_ raw: String) -> String? {
    guard var components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
    components.fragment = nil
    var items = (components.queryItems ?? []).filter { $0.name.lowercased() != "format" }
    items.sort { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
    components.queryItems = items.isEmpty ? nil : items
    return components.url?.absoluteString
  }

  private static func headerName(_ disposition: String) -> String? {
    guard let range = disposition.range(of: "filename\\*?=", options: [.regularExpression, .caseInsensitive]) else { return nil }
    var value = String(disposition[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    if let semi = value.firstIndex(of: ";") { value = String(value[..<semi]) }
    value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    if value.lowercased().hasPrefix("utf-8''") { value = String(value.dropFirst(7)) }
    if let decoded = value.removingPercentEncoding, !decoded.isEmpty { value = decoded }
    let base = (value as NSString).deletingPathExtension
    let cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? nil : String(cleaned.prefix(80))
  }

  // MARK: - 连接、日志、统计（原版页面数据）

  /// 菜单栏活跃连接列表：先按累计流量取前 100 条候选，再用相邻两次采样（至少间隔 0.3 秒）的累计字节差估算每条连接的实时速率；
  /// 只列出仍在活动表里的连接（已断开的不显示），按上传+下载的实时速率之和从高到低取前 limit 条，速率相同时按累计总流量排；
  /// 当前空闲（速率 0）的连接仍然保留，只是排在后面。menuActiveConnectionsCount 与首页的活跃连接数同源（内核活动表总数）。
  func refreshMenuConnections(limit: Int) async {
    guard isRunning else {
      clearMenuConnections()
      return
    }
    do {
      let raw = try await vpn.request("core.connectionPage", [
        "tab": "active", "sort": "traffic", "descending": true, "page": 1, "pageSize": 100,
      ])
      guard let dictionary = raw as? [String: Any] else { return }
      let data = try JSONSerialization.data(withJSONObject: dictionary)
      let decoded = try JSONDecoder().decode(NativeConnectionPage.self, from: data)
      let rows = decoded.rows ?? []
      let now = Date()
      var rates: [String: MenuConnectionRate] = [:]
      var samples: [String: (up: Int64, down: Int64, at: Date)] = [:]
      for row in rows {
        let up = row.upload ?? 0
        let down = row.download ?? 0
        if let previous = menuConnectionSamples[row.id] {
          let elapsed = now.timeIntervalSince(previous.at)
          if elapsed >= 0.3 {
            rates[row.id] = MenuConnectionRate(
              up: Int64(Double(max(0, up - previous.up)) / elapsed),
              down: Int64(Double(max(0, down - previous.down)) / elapsed)
            )
          }
        }
        samples[row.id] = (up, down, now)
      }
      let hadPreviousSamples = rows.contains { menuConnectionSamples[$0.id] != nil }
      let ranked = rows
        .compactMap { row -> (row: NativeConnectionRecord, rate: MenuConnectionRate, rateTotal: Int64, trafficTotal: Int64)? in
          guard let rate = rates[row.id] else { return nil }
          return (row, rate, rate.up + rate.down, (row.upload ?? 0) + (row.download ?? 0))
        }
        .sorted { a, b in
          // 按上传+下载的实时速率之和从高到低；速率相同时再按累计总流量从高到低。
          if a.rateTotal != b.rateTotal { return a.rateTotal > b.rateTotal }
          return a.trafficTotal > b.trafficTotal
        }
        .prefix(max(1, limit))
      let newRows = ranked.map(\.row)
      let newRates = Dictionary(uniqueKeysWithValues: ranked.map { ($0.row.id, $0.rate) })
      // 每秒轮询只在展示内容真的变化时才写 @Published，避免无流量时也整面板重算。
      let rowsChanged = menuConnections.count != newRows.count || zip(menuConnections, newRows).contains { old, new in
        old.id != new.id || old.destination != new.destination || old.destinationHost != new.destinationHost
          || old.upload != new.upload || old.download != new.download
      }
      if rowsChanged { menuConnections = newRows }
      if menuConnectionRates != newRates { menuConnectionRates = newRates }
      menuConnectionSamples = samples
      let newActiveCount = decoded.active ?? rows.count
      if menuActiveConnectionsCount != newActiveCount { menuActiveConnectionsCount = newActiveCount }
      let newReady = rows.isEmpty || hadPreviousSamples
      if menuConnectionsReady != newReady { menuConnectionsReady = newReady }
    } catch {
      // 菜单列表读取失败不影响主流程，下次轮询重试。
    }
  }

  func clearMenuConnections() {
    if !menuConnections.isEmpty { menuConnections = [] }
    if !menuConnectionRates.isEmpty { menuConnectionRates = [:] }
    if menuConnectionsReady { menuConnectionsReady = false }
    if menuActiveConnectionsCount != 0 { menuActiveConnectionsCount = 0 }
    menuConnectionSamples = [:]
  }

  /// 菜单里点某条连接：通知首页展开并定位高亮那一行。
  func focusConnection(_ id: String) {
    focusedConnectionId = id
    focusedConnectionToken += 1
  }

  /// 取走一次待处理的跳转目标并清空；再次进入首页时不会重复跳转。
  func consumeFocusedConnection() -> String? {
    guard let id = focusedConnectionId else { return nil }
    focusedConnectionId = nil
    return id
  }

  /// 分页拉取活跃连接：内核只序列化当前页，首页只渲染这一页，避免完整连接列表每秒重绘与 JSON 编解码峰值。
  func refreshConnections(page: Int? = nil) async {
    if let page { connectionsPage = max(0, page) }
    let requestedPage = connectionsPage
    do {
      let raw = try await vpn.request("core.connectionPage", [
        "tab": "active", "sort": connectionSort, "descending": connectionSortDescending, "page": requestedPage, "pageSize": connectionsPageSize,
      ])
      guard let dictionary = raw as? [String: Any] else { return }
      let data = try JSONSerialization.data(withJSONObject: dictionary)
      let decoded = try JSONDecoder().decode(NativeConnectionPage.self, from: data)
      guard requestedPage == connectionsPage else { return }
      connections = decoded.rows ?? []
      connectionsActiveCount = decoded.active ?? 0
      connectionsClosedCount = decoded.closed ?? 0
      connectionsMatchedCount = decoded.matched ?? connections.count
      connectionsPage = decoded.page ?? requestedPage
      connectionsError = nil
    } catch {
      if requestedPage == connectionsPage { connectionsError = describe(error) }
    }
  }

  func setConnectionsPage(_ page: Int) {
    let target = min(max(0, page), max(0, connectionsPageCount - 1))
    guard target != connectionsPage else { return }
    Task { await refreshConnections(page: target) }
  }

  func setConnectionSort(_ sort: String) {
    guard ["time", "upload", "download", "traffic"].contains(sort), sort != connectionSort else { return }
    connectionSort = sort
    connectionsPage = 0
    UserDefaults.standard.set(sort, forKey: connectionSortKey)
    if isRunning { Task { await refreshConnections(page: 0) } }
  }

  func toggleConnectionSortDirection() {
    connectionSortDescending.toggle()
    connectionsPage = 0
    UserDefaults.standard.set(connectionSortDescending, forKey: connectionSortDescendingKey)
    if isRunning { Task { await refreshConnections(page: 0) } }
  }

  var connectionSortDirectionLabel: String {
    if connectionSort == "time" { return connectionSortDescending ? "最短优先" : "最长优先" }
    return connectionSortDescending ? "从高到低" : "从低到高"
  }

  func setConnectionsPageSize(_ size: Int) {
    guard size == 5 || size == 10 else { return }
    connectionsPageSize = size
    connectionsPage = 0
    UserDefaults.standard.set(size, forKey: connectionPageSizeKey)
    if isRunning { Task { await refreshConnections(page: 0) } }
  }

  func closeConnection(_ id: String) {
    guard !busy, let instance = snapshot?.instanceId, !instance.isEmpty else { return }
    Task {
      busy = true
      defer { busy = false }
      do {
        _ = try await vpn.request("core.closeConnection", ["id": id, "instanceId": instance])
        await refreshConnections()
        await refreshSnapshot()
      } catch {
        notify(.closeConnectionFailed, "关闭连接失败：\(describe(error))")
        await refreshConnections()
      }
    }
  }

  /// 本地运行日志文件：Core-tunnel/logs/core.log（跨启动追加，轮转保留 core.log.1）。
  /// Core-tunnel 由内核初始化创建（0755），不能用校验 0700 的 localCheckDirectory 取。
  var coreLogFileURL: URL? {
    #if os(macOS)
    guard let tunnel = try? NodexAppleConfiguration.container().appendingPathComponent("Core-tunnel", isDirectory: true) else { return nil }
    return tunnel.appendingPathComponent("logs", isDirectory: true).appendingPathComponent("core.log")
    #else
    return nil
    #endif
  }

  func openCoreLogFile() {
    #if os(macOS)
    guard let url = coreLogFileURL else { notify(.maintenanceFileMissing, "无法定位本地日志文件"); return }
    if FileManager.default.fileExists(atPath: url.path) {
      NSWorkspace.shared.open(url)
    } else {
      let folder = url.deletingLastPathComponent()
      if FileManager.default.fileExists(atPath: folder.path) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
      notify(.maintenanceFileMissing, "尚未生成本地日志文件，连接一次后会自动创建")
    }
    #endif
  }

  func clearLogs() {
    guard !busy else { return }
    Task {
      busy = true
      defer { busy = false }
      do {
        _ = try await vpn.request("logs.clear", [:])
        // 内核清空后日志 id 继续递增，日志页的增量游标检测不到变化，需要显式通知它丢弃缓存。
        NotificationCenter.default.post(name: .nodexLogsCleared, object: nil)
        logEvent("日志已清空")
      } catch {
        notify(.maintenanceClearFailed, "清空日志失败：\(describe(error))")
      }
    }
  }

  /// 读取日汇总与目标域名排行；allProfiles 为 true 时聚合所有仍保有历史记录的订阅（含已删除订阅）。
  func refreshStatistics(days: Int, page: Int = 1, profileId: String? = nil, allProfiles: Bool = false) async {
    var payload: [String: Any] = ["days": days, "page": page]
    if !allProfiles {
      guard let target = profileId ?? activeProfile?.id else {
        statistics = nil
        statisticsError = "尚未选择订阅"
        return
      }
      // 已删除订阅的记录仍保留在本地统计库里，按历史 id 直接查询。
      payload["profileIds"] = [target]
    }
    do {
      // 全部订阅：不传 profileIds，由内核聚合本地全部历史记录（含已删除订阅）。
      let raw = try await vpn.traffic("traffic.get", payload)
      guard let dictionary = raw as? [String: Any] else { return }
      let data = try JSONSerialization.data(withJSONObject: dictionary)
      let decoded = try JSONDecoder().decode(NativeTrafficResult.self, from: data)
      statistics = decoded
      if let retention = decoded.retentionDays, retention != trafficRetentionDays { trafficRetentionDays = retention }
      statisticsError = nil
    } catch {
      statisticsError = describe(error)
    }
  }

  /// 从内核读取当前流量保留天数（不依赖统计页是否打开）。
  func refreshTrafficRetention() async {
    do {
      let raw = try await vpn.traffic("traffic.get", ["profileIds": [], "days": 0])
      guard let dictionary = raw as? [String: Any] else { return }
      let data = try JSONSerialization.data(withJSONObject: dictionary)
      let decoded = try JSONDecoder().decode(NativeTrafficResult.self, from: data)
      if let retention = decoded.retentionDays { trafficRetentionDays = retention }
    } catch {
      // 读取保留天数失败不打断设置页其他功能。
    }
  }

  func setTrafficRetentionDays(_ days: Int) {
    guard (1...180).contains(days), !busy else { return }
    Task {
      busy = true
      defer { busy = false }
      do {
        let raw = try await vpn.traffic("traffic.retention", ["retentionDays": days])
        if let dictionary = raw as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: dictionary),
           let decoded = try? JSONDecoder().decode(NativeTrafficResult.self, from: data) {
          trafficRetentionDays = decoded.retentionDays ?? days
        } else {
          trafficRetentionDays = days
        }
        statistics = nil
        trafficFetchedAt = nil
        logEvent("统计记录保存时长已设为 \(trafficRetentionDays) 天")
      } catch {
        logEvent("设置统计保存时长失败：\(describe(error))", level: "warning")
      }
    }
  }

  /// 清空全部订阅（含历史遗留）的本地流量统计记录。
  func clearAllStatistics() {
    guard !busy else { return }
    Task {
      busy = true
      defer { busy = false }
      do {
        _ = try await vpn.traffic("traffic.clear", ["all": true])
        statistics = nil
        statisticsError = nil
        trafficFetchedAt = nil
        logEvent("统计记录已清空")
      } catch {
        notify(.maintenanceClearFailed, "清空统计记录失败：\(describe(error))")
      }
    }
  }

  // MARK: - 本地敏感状态加密（AES-256-GCM，经 NodexSecureStore 的钥匙串密钥）

  private func loadSecureValue<T: Codable>(_ type: T.Type, secureKey: String, legacyDefaultKey: String) -> T? {
    if let stored = try? store.read(secureKey) as? [String: Any],
       let payload = stored["payload"] as? String, let data = Data(base64Encoded: payload),
       let decoded = try? JSONDecoder().decode(T.self, from: data) {
      UserDefaults.standard.removeObject(forKey: legacyDefaultKey)
      return decoded
    }
    guard let legacy = UserDefaults.standard.data(forKey: legacyDefaultKey),
          let decoded = try? JSONDecoder().decode(T.self, from: legacy) else { return nil }
    if let data = try? JSONEncoder().encode(decoded) {
      _ = try? store.write(secureKey, value: ["payload": data.base64EncodedString()])
      UserDefaults.standard.removeObject(forKey: legacyDefaultKey)
    }
    return decoded
  }

  private func saveSecureValue<T: Encodable>(_ value: T, secureKey: String, legacyDefaultKey: String) {
    guard let data = try? JSONEncoder().encode(value) else { return }
    _ = try? store.write(secureKey, value: ["payload": data.base64EncodedString()])
    if UserDefaults.standard.object(forKey: legacyDefaultKey) != nil {
      UserDefaults.standard.removeObject(forKey: legacyDefaultKey)
    }
  }

  // MARK: - 链式节点管理（独立 Swift 编译器见 ProxyChains.swift）

  private func loadProxyChains() {
    if let decoded = loadSecureValue([String: [NativeProxyChain]].self, secureKey: "secure." + proxyChainsKey, legacyDefaultKey: proxyChainsKey) {
      proxyChainsByProfile = decoded
    }
    var changed = false
    for profile in profiles where proxyChainsByProfile[profile.id] == nil {
      if let legacy = profile.proxyChains, !legacy.isEmpty {
        proxyChainsByProfile[profile.id] = legacy
        changed = true
      }
    }
    if changed { persistProxyChains() }
  }

  private func persistProxyChains() {
    saveSecureValue(proxyChainsByProfile, secureKey: "secure." + proxyChainsKey, legacyDefaultKey: proxyChainsKey)
  }

  var activeProxyChains: [NativeProxyChain] {
    guard let id = activeProfileId else { return [] }
    return proxyChainsByProfile[id] ?? []
  }

  func chainCompileIssue(for chain: NativeProxyChain) -> String? {
    chainCompileIssues[chain.name] ?? chainCompileIssues[chain.id]
  }

  private func commitProxyChains(_ next: [NativeProxyChain], message: String) {
    guard let profileId = activeProfileId else { return }
    proxyChainsByProfile[profileId] = next
    persistProxyChains()
    offlinePreviewKey = nil
    offlinePreview = nil
    ensureOfflinePreview()
    logEvent(message)
    if isRunning, let profile = activeProfile {
      Task { await startCore(profile: profile, switching: true) }
    }
  }

  func addProxyChain(_ chain: NativeProxyChain) {
    guard activeProfileId != nil else { notify(.rulesBlocked, "请先导入订阅"); return }
    var next = activeProxyChains
    next.append(chain)
    commitProxyChains(next, message: "已添加链式节点：\(chain.name)")
  }

  func updateProxyChain(_ chain: NativeProxyChain) {
    guard let profileId = activeProfileId else { return }
    var next = activeProxyChains
    guard let index = next.firstIndex(where: { $0.id == chain.id }) else { return }
    let oldName = next[index].name
    next[index] = chain
    // 重命名时同步更新同订阅里把它作为前置的链式节点，避免引用悬空。
    if oldName != chain.name, !oldName.isEmpty {
      for i in next.indices where i != index {
        guard next[i].customFirstHop == nil, (next[i].firstHopProfileId ?? profileId) == profileId, next[i].firstHop == oldName else { continue }
        next[i].firstHop = chain.name
      }
    }
    commitProxyChains(next, message: "已更新链式节点：\(chain.name)")
  }

  func deleteProxyChain(_ id: String) {
    var next = activeProxyChains
    guard let index = next.firstIndex(where: { $0.id == id }) else { return }
    let removed = next.remove(at: index)
    commitProxyChains(next, message: "已删除链式节点：\(removed.name)")
  }

  func setProxyChainEnabled(_ id: String, enabled: Bool) {
    var next = activeProxyChains
    guard let index = next.firstIndex(where: { $0.id == id }) else { return }
    next[index].enabled = enabled
    commitProxyChains(next, message: enabled ? "已启用链式节点" : "已停用链式节点")
  }

  // MARK: - 规则页数据

  /// 从当前订阅的已保存配置解析静态规则列表；按配置版本缓存，不常驻原始 YAML。
  func ensureConfigRules() {
    guard let profile = activeProfile else {
      configRules = []
      configRulesKey = nil
      return
    }
    let key = "\(profile.id)|\(profile.revision)"
    guard configRulesKey != key || configRules.isEmpty else { return }
    configRulesKey = key
    configRules = NativeConfigRulesParser.parse(profile.config)
  }

  private func loadDisabledRules() {
    if let decoded = loadSecureValue([String: Set<Int>].self, secureKey: "secure." + disabledRulesKey, legacyDefaultKey: disabledRulesKey) {
      disabledRulesByProfile = decoded
    }
  }

  private func persistDisabledRules() {
    saveSecureValue(disabledRulesByProfile, secureKey: "secure." + disabledRulesKey, legacyDefaultKey: disabledRulesKey)
  }

  var savedDisabledRuleIndices: Set<Int> {
    guard let id = activeProfileId else { return [] }
    return disabledRulesByProfile[id] ?? []
  }

  private func loadCustomRules() {
    // 新格式：用户级全局自定义规则（独立于任何订阅）。
    if let decoded = loadSecureValue([NativeCustomRule].self, secureKey: "secure." + customRulesUserKey, legacyDefaultKey: customRulesUserKey) {
      customRules = decoded
      return
    }
    // 一次性迁移旧版按订阅保存的规则：优先当前订阅；没有则按现有订阅顺序合并去重。
    if let legacy = loadSecureValue([String: [NativeCustomRule]].self, secureKey: "secure." + customRulesKey, legacyDefaultKey: customRulesKey), !legacy.isEmpty {
      var chosen: [NativeCustomRule] = []
      if let activeId = storedActiveProfileId, let rules = legacy[activeId], !rules.isEmpty {
        chosen = rules
      } else {
        var seen = Set<String>()
        for profile in profiles {
          for rule in legacy[profile.id] ?? [] where seen.insert(rule.id).inserted { chosen.append(rule) }
        }
        if chosen.isEmpty {
          for key in legacy.keys.sorted() {
            for rule in legacy[key] ?? [] where seen.insert(rule.id).inserted { chosen.append(rule) }
          }
        }
      }
      if !chosen.isEmpty {
        customRules = chosen
        persistCustomRules()
        resetAllDisabledRuleIndicesAfterGlobalRulesMigration()
        return
      }
    }
    // 更早的旧客户端把自定义规则放在各订阅记录里；首次升级时接管第一组非空规则。
    for profile in profiles {
      if let legacy = profile.routingRules, !legacy.isEmpty {
        customRules = legacy
        persistCustomRules()
        resetAllDisabledRuleIndicesAfterGlobalRulesMigration()
        return
      }
    }
  }

  /// 自定义规则从按订阅迁移为全局后，所有订阅的最终规则序号都可能变化：清空全部停用序号，避免错位停用。
  private func resetAllDisabledRuleIndicesAfterGlobalRulesMigration() {
    guard !disabledRulesByProfile.isEmpty else { return }
    disabledRulesByProfile = [:]
    persistDisabledRules()
  }

  private func persistCustomRules() {
    saveSecureValue(customRules, secureKey: "secure." + customRulesUserKey, legacyDefaultKey: customRulesUserKey)
  }

  /// 兼容旧调用方：自定义规则现在全部是用户级全局规则，不再按订阅区分。
  var activeCustomRules: [NativeCustomRule] { customRules }

  private var effectiveRulesCache: [NativeConfigRule] = []
  private var effectiveRulesCacheKey = ""

  /// 最终生效规则 = 启用的本地自定义规则（按顺序在前）+ 订阅配置规则。
  /// 按自定义规则代数与当前配置规则缓存，避免规则页每次绘制都重新拼装全部规则（订阅规则多时很耗时）。
  var effectiveRules: [NativeConfigRule] {
    let key = "\(customRulesGeneration)|\(configRulesKey ?? "-")|\(configRules.count)|\(customRules.count)"
    if key != effectiveRulesCacheKey {
      effectiveRulesCache = NativeCustomRuleConfig.effectiveRules(customRules: customRules, configRules: configRules)
      effectiveRulesCacheKey = key
    }
    return effectiveRulesCache
  }

  private func commitCustomRules(_ next: [NativeCustomRule], message: String) {
    customRules = next
    // 规则集变化会触发内核重建规则实例（计数器归零、序号偏移），命中基线随之失效。
    customRulesGeneration += 1
    persistCustomRules()
    // 自定义规则是全局的：数量/顺序改变会让所有订阅的最终规则序号偏移，清空全部订阅的停用序号，
    // 之后由重连后的内核实际状态重新校准，避免其他订阅沿用旧序号停用错规则。
    if !disabledRulesByProfile.isEmpty {
      disabledRulesByProfile = [:]
      persistDisabledRules()
    }
    requestNotificationAuthorizationIfNeeded(for: next)
    logEvent(message)
    // 即使当前没有订阅或未连接，自定义规则也已保存，导入订阅并连接后自动生效。
    if isRunning, let profile = activeProfile {
      Task { await startCore(profile: profile, switching: true, ruleHotOnly: true) }
    }
  }

  func addCustomRules(_ rules: [NativeCustomRule]) {
    var next = activeCustomRules
    var seen = Set(next.map { $0.raw.lowercased() })
    var added = 0
    for rule in rules {
      guard seen.insert(rule.raw.lowercased()).inserted else { continue }
      next.append(rule)
      added += 1
    }
    guard added > 0 else { notify(.rulesImportNoChange, "没有新增规则（可能已存在）"); return }
    commitCustomRules(next, message: "已导入 \(added) 条自定义规则")
  }

  func addCustomRule(_ rule: NativeCustomRule) {
    var next = activeCustomRules
    next.append(rule)
    commitCustomRules(next, message: "已添加规则：\(rule.raw)")
  }

  func updateCustomRule(_ rule: NativeCustomRule) {
    var next = activeCustomRules
    guard let index = next.firstIndex(where: { $0.id == rule.id }) else { return }
    next[index] = rule
    commitCustomRules(next, message: "已更新规则：\(rule.raw)")
  }

  func deleteCustomRule(_ id: String) {
    var next = activeCustomRules
    guard let index = next.firstIndex(where: { $0.id == id }) else { return }
    let removed = next.remove(at: index)
    commitCustomRules(next, message: "已删除规则：\(removed.raw)")
  }

  func setCustomRuleEnabled(_ id: String, enabled: Bool) {
    var next = activeCustomRules
    guard let index = next.firstIndex(where: { $0.id == id }) else { return }
    next[index].enabled = enabled
    commitCustomRules(next, message: enabled ? "已启用规则" : "已停用规则")
  }

  func moveCustomRule(_ id: String, upward: Bool) {
    var next = activeCustomRules
    guard let index = next.firstIndex(where: { $0.id == id }) else { return }
    let target = upward ? index - 1 : index + 1
    guard next.indices.contains(target) else { return }
    next.swapAt(index, target)
    commitCustomRules(next, message: "已调整规则顺序")
  }

  /// 记录最近一个真正的前台普通 App（忽略 Nodex 自己与菜单栏/后台辅助程序，防止 thaw 等工具干扰快捷添加）。
  func trackForegroundApplication(_ app: NSRunningApplication?) {
    guard let app, !app.isTerminated, app.activationPolicy == .regular else { return }
    let bundle = app.bundleIdentifier ?? ""
    if bundle == (Bundle.main.bundleIdentifier ?? "") { return }
    lastForegroundAppName = app.localizedName
    lastForegroundAppPath = app.executableURL?.path
    lastForegroundBundleId = app.bundleIdentifier
  }

  /// 菜单面板打开时优先使用最近一个普通前台 App；当前前台若是 Nodex 或菜单栏工具则回退到最近记录。
  func captureFrontmostForQuickAdd() {
    let current = NSWorkspace.shared.frontmostApplication
    let ownBundle = Bundle.main.bundleIdentifier ?? ""
    if let current, current.activationPolicy == .regular, !current.isTerminated, current.bundleIdentifier != ownBundle {
      trackForegroundApplication(current)
    }
    quickAddAppName = lastForegroundAppName
    quickAddAppPath = lastForegroundAppPath
    quickAddBundleId = lastForegroundBundleId
  }

  private func persistBrowserAutomationStates() {
    if let data = try? JSONEncoder().encode(browserAutomationStates) {
      UserDefaults.standard.set(data, forKey: browserAutomationStatesKey)
    }
  }

  /// 设置页手动请求/重新请求浏览器自动化权限。
  func requestBrowserAutomation(bundleId: String) {
    guard let target = BrowserAutomationTarget.supported.first(where: { $0.bundleId == bundleId }) else { return }
    browserPermissionNotice = "正在请求读取 \(target.name) 当前标签页的权限…"
    Task {
      let result = await BrowserAutomationRunner.run(target)
      if let url = result.url, let host = Self.fullHostname(from: url), !host.isEmpty {
        browserAutomationStates[bundleId] = "allowed"
        persistBrowserAutomationStates()
        browserPermissionNotice = "已获得权限：可读取 \(target.name) 当前标签页域名（\(host)）"
      } else if result.denied {
        browserAutomationStates[bundleId] = "denied"
        persistBrowserAutomationStates()
        browserPermissionNotice = "未获得 \(target.name) 权限。系统不会再次弹窗；请点「打开系统设置」，在 隐私与安全性 → 自动化 中允许 Bix 控制 \(target.name)。"
      } else {
        browserPermissionNotice = "未能读取 \(target.name) 当前标签页：请确认浏览器已打开一个窗口后重试。\(result.errorText.map { "（\(String($0.prefix(160)))）" } ?? "")"
      }
    }
  }

  func browserAutomationStatusText(for bundleId: String) -> String {
    switch browserAutomationStates[bundleId] {
    case "allowed": return "已授权"
    case "denied": return "已拒绝"
    default: return "未检测"
    }
  }

  /// 从浏览器 URL 提取完整主机名（保留所有子域，如 www.example.com；去掉末尾点和端口）。
  static func fullHostname(from raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let host = URLComponents(string: trimmed)?.host?.lowercased(), !host.isEmpty {
      return host.hasSuffix(".") ? String(host.dropLast()) : host
    }
    // 对不规范 URL 回退：取 scheme:// 之后到 / 之前的部分并去端口。
    if let range = trimmed.range(of: "://") {
      var authority = String(trimmed[range.upperBound...].prefix { $0 != "/" && $0 != "?" && $0 != "#" })
      if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
      if !authority.hasPrefix("["), let colon = authority.lastIndex(of: ":") { authority = String(authority[..<colon]) }
      let host = authority.lowercased()
      return host.isEmpty ? nil : host
    }
    return nil
  }

  /// 菜单「添加规则…」：普通 App 默认用完整可执行路径（PROCESS-PATH）；浏览器采集当前标签页域名 + 匹配连接的域名候选。
  func requestQuickAddRule() {
    if quickAddAppName == nil, quickAddAppPath == nil, quickAddBundleId == nil { captureFrontmostForQuickAdd() }
    let appName = quickAddAppName
    let appPath = quickAddAppPath
    let bundleId = quickAddBundleId
    Task {
      await refreshConnections()
      let browserBundleHints = ["com.apple.safari", "com.google.chrome", "com.microsoft.edgemac", "company.thebrowser.browser", "org.mozilla.firefox", "com.brave.browser", "com.kagi.kagimacos", "com.operasoftware.opera"]
      let lowerName = appName?.lowercased() ?? ""
      let lowerBundle = bundleId?.lowercased() ?? ""
      let isBrowser = browserBundleHints.contains(lowerBundle) || ["safari", "chrome", "chromium", "edge", "arc", "firefox", "brave", "orion", "opera"].contains { lowerName.contains($0) }
      var domains: [String] = []
      if isBrowser {
        if let target = BrowserAutomationTarget.target(bundleId: bundleId ?? "", appName: appName ?? ""),
           browserAutomationStates[target.bundleId] != "denied" {
          let result = await BrowserAutomationRunner.run(target)
          if let tabURL = result.url, let host = Self.fullHostname(from: tabURL), !host.isEmpty {
            domains.append(host)
            if browserAutomationStates[target.bundleId] != "allowed" {
              browserAutomationStates[target.bundleId] = "allowed"
              persistBrowserAutomationStates()
            }
          } else if result.denied {
            // 记住拒绝状态：之后快捷添加直接回退连接域名，不再反复请求系统弹窗/osascript。
            browserAutomationStates[target.bundleId] = "denied"
            persistBrowserAutomationStates()
          }
        }
        let hintTokens = ["safari", "chrome", "chromium", "edge", "arc", "firefox", "brave", "orion", "opera"]
        var browserDomains: [String] = []
        var seen = Set(domains)
        for connection in connections {
          guard let host = connection.destinationHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty, seen.insert(host).inserted else { continue }
          let process = connection.process?.lowercased() ?? ""
          let matches = !process.isEmpty && (process.contains(lowerName) || hintTokens.contains { token in (lowerName.contains(token) || lowerBundle.contains(token)) && process.contains(token) })
          if matches { browserDomains.append(host) }
        }
        // 仅使用明确属于该浏览器进程的连接候选；不把其他 App/后台请求的域名混进来。
        for host in browserDomains where domains.count < 8 && seen.insert(host).inserted { domains.append(host) }
      }
      ruleDraftRequest = RuleDraftContext(id: UUID(), appName: appName, appPath: appPath, domains: isBrowser ? domains : [])
      NotificationCenter.default.post(name: .nodexOpenRules, object: nil)
    }
  }

  /// 活跃连接行内的快捷添加规则：目标域名已被现有自定义规则覆盖时直接打开那条规则进入修改；
  /// 未覆盖时以该域名预填 DOMAIN-SUFFIX 草稿新建；连接没有域名（纯 IP）时回退归属进程规则（PROCESS-NAME）。
  func requestRuleAdd(for connection: NativeConnectionRecord) {
    let host = connection.destinationHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    let looksLikeIP = host.contains(":") || (!host.isEmpty && host.allSatisfy { $0.isNumber || $0 == "." })
    let isDomain = !host.isEmpty && !looksLikeIP
    let context = RuleDraftContext(id: UUID(), appName: connection.process, appPath: nil, domains: isDomain ? [host] : [])
    if let covered = isDomain ? customRuleCovering(host: host) : nil {
      ruleEditRequest = RuleEditorRequest(rule: covered, context: context, isNew: false)
    } else {
      ruleDraftRequest = RuleDraftContext(id: UUID(), appName: connection.process, appPath: nil, domains: context.domains)
    }
    NotificationCenter.default.post(name: .nodexOpenRules, object: nil)
  }

  /// 按 mihomo 域名类规则语义（存储顺序）查找第一条命中 host 的启用自定义规则。
  private func customRuleCovering(host: String) -> NativeCustomRule? {
    let rules = customRules
    guard !rules.isEmpty else { return nil }
    for rule in rules where rule.enabled {
      let value = rule.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if value.isEmpty { continue }
      switch rule.type.uppercased() {
      case "DOMAIN": if host == value { return rule }
      case "DOMAIN-SUFFIX": if host == value || host.hasSuffix("." + value) { return rule }
      case "DOMAIN-KEYWORD": if host.contains(value) { return rule }
      case "DOMAIN-REGEX":
        if let regex = try? NSRegularExpression(pattern: value, options: [.caseInsensitive]),
           regex.firstMatch(in: host, range: NSRange(host.startIndex..., in: host)) != nil { return rule }
      default: break
      }
    }
    return nil
  }

  func consumeRuleEditRequest() -> RuleEditorRequest? {
    let request = ruleEditRequest
    ruleEditRequest = nil
    return request
  }

  func consumeRuleDraftRequest() -> RuleDraftContext? {
    let context = ruleDraftRequest
    ruleDraftRequest = nil
    return context
  }

  /// 连接后读取内核最终规则顺序的命中次数与停用状态，并以内核实际状态校准本机停用记录。
  func refreshRules() async {
    guard isRunning, let revision = snapshot?.revision, !revision.isEmpty, let profileId = snapshot?.profileId, !profileId.isEmpty else {
      liveRuleHits = []
      return
    }
    do {
      let raw = try await vpn.request("core.rules.get", ["profileId": profileId, "revision": revision])
      if let array = raw as? [Any] {
        let data = try JSONSerialization.data(withJSONObject: array)
        let hits = try JSONDecoder().decode([NativeRuleHit].self, from: data)
        liveRuleHits = hits
        let actual = Set(hits.filter { $0.disabled == true }.map(\.index))
        if disabledRulesByProfile[profileId] != actual {
          disabledRulesByProfile[profileId] = actual
          persistDisabledRules()
        }
      } else {
        liveRuleHits = []
      }
      rulesError = nil
    } catch {
      rulesError = describe(error)
    }
  }

  /// 启用/停用最终规则列表中的一条规则（仅在运行中且实时规则与配置规则可对齐时可用）。
  func setRuleEnabled(index: Int, enabled: Bool) {
    guard !busy, isRunning, let revision = snapshot?.revision, !revision.isEmpty,
          let profileId = snapshot?.profileId, !profileId.isEmpty else {
      notify(.rulesBlocked, "连接后才能启用或停用规则")
      return
    }
    guard liveRuleHits.count == effectiveRules.count else {
      notify(.rulesBlocked, "实时规则含覆写或脚本，与最终规则不一致，暂不支持在此切换")
      return
    }
    let disabled = !enabled
    Task {
      busy = true
      defer { busy = false }
      do {
        _ = try await vpn.request("core.rules.set", ["index": index, "profileId": profileId, "revision": revision, "disabled": disabled])
        await refreshRules()
        var set = disabledRulesByProfile[profileId] ?? []
        if disabled { set.insert(index) } else { set.remove(index) }
        disabledRulesByProfile[profileId] = set
        persistDisabledRules()
        logEvent(disabled ? "已停用第 \(index + 1) 条规则" : "已启用第 \(index + 1) 条规则")
      } catch {
        notify(.rulesToggleFailed, "切换规则失败：\(describe(error))")
        await refreshRules()
      }
    }
  }

  // MARK: - 路由追踪（core.rules.trace）

  /// 用当前运行内核实际生效的规则追踪一个目标的路由结果。
  func traceRule(host: String, port: Int, network: String, process: String, processPath: String) async throws -> NativeRuleTraceResult {
    guard isRunning, let revision = snapshot?.revision, !revision.isEmpty,
          let profileId = snapshot?.profileId, !profileId.isEmpty,
          let instance = snapshot?.instanceId, !instance.isEmpty else {
      throw SubscriptionImportError(message: "请先在首页启动连接，追踪使用当前实际生效的规则")
    }
    var payload: [String: Any] = [
      "profileId": profileId, "revision": revision, "expectedInstanceId": instance,
      "host": host.trimmingCharacters(in: .whitespacesAndNewlines), "network": network,
    ]
    if port > 0 { payload["port"] = port }
    let proc = process.trimmingCharacters(in: .whitespacesAndNewlines)
    if !proc.isEmpty { payload["process"] = proc }
    let path = processPath.trimmingCharacters(in: .whitespacesAndNewlines)
    if !path.isEmpty { payload["processPath"] = path }
    let raw = try await vpn.request("core.rules.trace", payload)
    guard let dictionary = raw as? [String: Any] else {
      throw SubscriptionImportError(message: "路由追踪响应格式无效")
    }
    let data = try JSONSerialization.data(withJSONObject: dictionary)
    return try JSONDecoder().decode(NativeRuleTraceResult.self, from: data)
  }

  // MARK: - 订阅定时更新（普通订阅按链接；Flybit 账号订阅先刷新账户链接再比对更新）

  private func loadAutoUpdateSettings() {
    let defaults = UserDefaults.standard
    if defaults.object(forKey: autoUpdateEnabledKey) != nil { autoUpdateEnabled = defaults.bool(forKey: autoUpdateEnabledKey) }
    let hours = defaults.integer(forKey: autoUpdateIntervalKey)
    if hours > 0 { autoUpdateIntervalHours = hours }
    if let data = defaults.data(forKey: autoUpdateLastByProfileKey),
       let decoded = try? JSONDecoder().decode([String: Double].self, from: data) { autoUpdateLastByProfile = decoded }
    let stamp = defaults.double(forKey: autoUpdateLastRunKey)
    if stamp > 0 { autoUpdateLastRun = Date(timeIntervalSince1970: stamp) }
  }

  private func persistAutoUpdateSettings() {
    let defaults = UserDefaults.standard
    defaults.set(autoUpdateEnabled, forKey: autoUpdateEnabledKey)
    defaults.set(autoUpdateIntervalHours, forKey: autoUpdateIntervalKey)
  }

  private func loadArchivedProfiles() {
    guard let data = UserDefaults.standard.data(forKey: archivedProfilesKey),
          let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return }
    archivedProfiles = decoded
  }

  private func persistArchivedProfiles() {
    guard let data = try? JSONEncoder().encode(archivedProfiles) else { return }
    UserDefaults.standard.set(data, forKey: archivedProfilesKey)
  }

  private func loadProfileSyncFailures() {
    guard let data = UserDefaults.standard.data(forKey: profileSyncFailuresKey),
          let decoded = try? JSONDecoder().decode([String: ProfileSyncFailure].self, from: data) else { return }
    profileSyncFailures = decoded
  }

  private func persistProfileSyncFailures() {
    guard let data = try? JSONEncoder().encode(profileSyncFailures) else { return }
    UserDefaults.standard.set(data, forKey: profileSyncFailuresKey)
  }

  /// 记录某条订阅最近一次在线同步失败的原因；卡片据此显示「同步失败」，下次同步成功即清除。
  private func recordProfileSyncFailure(_ id: String, message: String) {
    profileSyncFailures[id] = ProfileSyncFailure(message: message, at: Date())
    persistProfileSyncFailures()
  }

  /// 只有真正的下载/解析/账户取链接失败才记为同步失败；链接冲突、参数校验、本地存储读写不算。
  private func recordSyncFailureIfNeeded(_ id: String, error: Error) {
    if let importError = error as? SubscriptionImportError, !importError.isSyncFailure { return }
    recordProfileSyncFailure(id, message: error.localizedDescription)
  }

  private func clearProfileSyncFailure(_ id: String) {
    guard profileSyncFailures.removeValue(forKey: id) != nil else { return }
    persistProfileSyncFailures()
  }

  func setAutoUpdateEnabled(_ enabled: Bool) {
    autoUpdateEnabled = enabled
    persistAutoUpdateSettings()
  }

  func setAutoUpdateIntervalHours(_ hours: Int) {
    guard [1, 3, 6, 12, 24].contains(hours) else { return }
    autoUpdateIntervalHours = hours
    persistAutoUpdateSettings()
  }

  private func loadAutoNodeProbeSettings() {
    let minutes = UserDefaults.standard.integer(forKey: autoNodeProbeIntervalKey)
    if Self.autoNodeProbeIntervalOptions.contains(minutes) { autoNodeProbeIntervalMinutes = minutes }
  }

  /// 节点自动测速（健康探测）间隔：只接受预设值，最低 1 分钟；修改后下一次轮询按新间隔判断是否到期。
  func setAutoNodeProbeIntervalMinutes(_ minutes: Int) {
    guard Self.autoNodeProbeIntervalOptions.contains(minutes) else { return }
    autoNodeProbeIntervalMinutes = minutes
    UserDefaults.standard.set(minutes, forKey: autoNodeProbeIntervalKey)
  }

  private func autoUpdateLoop() async {
    while !Task.isCancelled {
      await runScheduledAutoUpdateIfDue()
      do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { break }
    }
  }

  private func runScheduledAutoUpdateIfDue() async {
    guard autoUpdateEnabled, !autoUpdateRunning, !busy, refreshingProfileId == nil else { return }
    let now = Date().timeIntervalSince1970
    let candidates = profiles.filter { ($0.url ?? "").isEmpty == false }
    guard !candidates.isEmpty else { return }
    // 首次启用时只建立时间基线，不立刻在后台发起全部订阅更新。
    if autoUpdateLastByProfile.isEmpty {
      for profile in candidates { autoUpdateLastByProfile[profile.id] = now }
      saveAutoUpdateLastByProfile()
      if autoUpdateLastRun == nil { autoUpdateLastRun = Date(); UserDefaults.standard.set(now, forKey: autoUpdateLastRunKey) }
      return
    }
    let interval = Double(max(1, autoUpdateIntervalHours)) * 3600
    let due = candidates.filter { now - (autoUpdateLastByProfile[$0.id] ?? 0) >= interval }
    guard !due.isEmpty else { return }
    await performAutoUpdate(profiles: due)
  }

  private func saveAutoUpdateLastByProfile() {
    if let data = try? JSONEncoder().encode(autoUpdateLastByProfile) {
      UserDefaults.standard.set(data, forKey: autoUpdateLastByProfileKey)
    }
  }

  /// 设置页「立即更新全部订阅」：无视间隔，逐个检查更新；Flybit 账号订阅先获取账户最新订阅链接。
  func checkSubscriptionsNow() {
    guard !autoUpdateRunning else { return }
    guard !busy else { notify(.refreshBlocked, "正在处理其他操作，请稍后再更新订阅"); return }
    guard refreshingProfileId == nil else { notify(.refreshBlocked, "正在刷新订阅，请稍后再更新全部订阅"); return }
    let candidates = profiles.filter { ($0.url ?? "").isEmpty == false }
    guard !candidates.isEmpty else {
      notify(.refreshBlocked, "没有可在线更新的订阅")
      return
    }
    Task { await performAutoUpdate(profiles: candidates) }
  }

  private func performAutoUpdate(profiles targets: [NativeStoredProfile]) async {
    guard !autoUpdateRunning, refreshingProfileId == nil else { return }
    autoUpdateRunning = true
    defer { autoUpdateRunning = false }
    let now = Date().timeIntervalSince1970
    var updatedNames: [String] = []
    var failures: [String] = []
    var activeRunningUpdated: String?
    for profile in targets {
      // 订阅可能在排队/网络等待期间被其他路径删除；跳过已不存在的项，避免以新 UUID 复活。
      guard profiles.contains(where: { $0.id == profile.id }) else { continue }
      let kind = profile.kind ?? "subscription"
      autoUpdateLastByProfile[profile.id] = now
      // 让这条订阅的卡片在更新期间显示「同步中…」；与手动刷新的标记分开，互不覆盖。
      autoUpdatingProfileIds.insert(profile.id)
      defer { autoUpdatingProfileIds.remove(profile.id) }
      // 账号订阅与链接订阅一样，直接按订阅里保存的链接同步；导入前再次确认目标仍在。
      guard profiles.contains(where: { $0.id == profile.id }) else { continue }
      do {
        let imported = try await importSubscription(urlString: profile.url ?? "", suggestedName: nil, kind: kind, activate: false, targetProfileId: profile.id).profile
        updatedNames.append(imported.name)
        // 以导入完成时的真实状态为准，而不是循环开始前的快照。
        if imported.id == activeProfileId, isRunning, snapshot?.profileId == imported.id { activeRunningUpdated = imported.id }
      } catch {
        failures.append("刷新订阅「\(profile.name)」失败：\(describe(error))")
        recordSyncFailureIfNeeded(profile.id, error: error)
      }
      saveAutoUpdateLastByProfile()
    }
    saveAutoUpdateLastByProfile()
    let stamp = Date()
    autoUpdateLastRun = stamp
    UserDefaults.standard.set(stamp.timeIntervalSince1970, forKey: autoUpdateLastRunKey)
    // 只有更新结束时仍是“正在运行的同一个当前订阅”才用新配置重连；用户已暂停/切换则不抢回。
    var reconnected: String?
    if let id = activeRunningUpdated, isRunning, activeProfileId == id, profiles.contains(where: { $0.id == id }) {
      if await applyImportedProfile(id) { reconnected = profiles.first { $0.id == id }?.name ?? "" }
    }
    // 成功与失败各只记一次：成功一条日志（合并重连结果），失败一条通知（内部记一次日志）。
    if !updatedNames.isEmpty {
      var message = "已自动更新 \(updatedNames.count) 个订阅：\(updatedNames.joined(separator: "、"))"
      if let reconnected { message += "；已用新配置重连「\(reconnected)」" }
      autoUpdateSummary = message
      logEvent(message)
    }
    if !failures.isEmpty {
      let message = failures.joined(separator: "；")
      if updatedNames.isEmpty { autoUpdateSummary = message } else { autoUpdateSummary = "\(autoUpdateSummary ?? "")；\(message)" }
      notify(.autoUpdateFailed, message)
    } else if updatedNames.isEmpty {
      autoUpdateSummary = "所有订阅均为最新"
      logEvent(autoUpdateSummary ?? "")
    }
  }


  private func loadOfflineSelections() {
    if let decoded = loadSecureValue([String: [String: String]].self, secureKey: "secure." + offlineSelectionsKey, legacyDefaultKey: offlineSelectionsKey) {
      offlineSelections = decoded
    }
  }

  private func persistOfflineSelections() {
    saveSecureValue(offlineSelections, secureKey: "secure." + offlineSelectionsKey, legacyDefaultKey: offlineSelectionsKey)
  }

  var hasNotifyRules: Bool {
    customRules.contains { $0.notify == true && $0.enabled }
  }

  private func loadRuleNotifyTimestamps() {
    guard let dict = UserDefaults.standard.dictionary(forKey: ruleNotifyAtKey) as? [String: Double] else { return }
    lastRuleNotifyAt = dict.compactMapValues { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
  }

  private func persistRuleNotifyTimestamps() {
    let dict = lastRuleNotifyAt.mapValues { $0.timeIntervalSince1970 }
    UserDefaults.standard.set(dict, forKey: ruleNotifyAtKey)
  }

  /// 通知检查间隔：开启通知规则里最小的通知间隔（秒），至少 1 秒。
  private func currentMinNotifyInterval() -> Int {
    let intervals = customRules.filter { $0.notify == true && $0.enabled }.map { $0.effectiveNotifyInterval }
    return max(1, intervals.min() ?? 0)
  }

  /// 轮询内核规则命中计数：对开启了通知的自定义规则，命中数增长且超出间隔时发系统通知。
  /// 首次采样只建立基线不触发通知；规则版本变化时重建基线。
  func checkRuleNotifications() async {
    guard isRunning, hasNotifyRules, !busy else { return }
    guard let profileId = activeProfileId, let revision = snapshot?.revision, !revision.isEmpty else { return }
    let baselineKey = "\(customRulesGeneration)|\(revision)"
    if ruleHitBaselineKey != baselineKey {
      ruleHitBaselineKey = baselineKey
      lastRuleHitCounts = [:]
    }
    do {
      let raw = try await vpn.request("core.rules.get", ["profileId": profileId, "revision": revision])
      guard let array = raw as? [Any] else { return }
      let data = try JSONSerialization.data(withJSONObject: array)
      let hits = try JSONDecoder().decode([NativeRuleHit].self, from: data)
      let rules = customRules
      var position = 0
      var watched: [(rule: NativeCustomRule, index: Int)] = []
      for rule in rules where rule.enabled && !rule.value.trimmingCharacters(in: .whitespaces).isEmpty {
        if rule.notify == true { watched.append((rule, position)) }
        position += 1
      }
      guard !watched.isEmpty else { return }
      for entry in watched {
        guard entry.index < hits.count, let text = hits[entry.index].hits, let count = UInt64(text) else { continue }
        let previous = lastRuleHitCounts[entry.index] ?? count
        lastRuleHitCounts[entry.index] = count
        guard count > previous else { continue }
        let now = Date()
        if let last = lastRuleNotifyAt[entry.rule.id], now.timeIntervalSince(last) < TimeInterval(entry.rule.effectiveNotifyInterval) { continue }
        lastRuleNotifyAt[entry.rule.id] = now
        persistRuleNotifyTimestamps()
        await postRuleHitNotification(for: entry.rule, newHits: Int(count - previous))
      }
    } catch {
      // 命中读取失败不打扰主流程，下次轮询重试。
    }
  }

  private func postRuleHitNotification(for rule: NativeCustomRule, newHits: Int) async {
    guard await ensureNotificationAuthorization() else { return }
    let content = UNMutableNotificationContent()
    content.title = "规则命中"
    let custom = rule.notifyText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    content.body = custom.isEmpty
      ? "\(rule.value) 命中 \(rule.type) → \(rule.target)" + (newHits > 1 ? "（新增 \(newHits) 次命中）" : "")
      : custom
    content.sound = .default
    let request = UNNotificationRequest(identifier: "rule-hit-\(rule.id)-\(Int(Date().timeIntervalSince1970))", content: content, trigger: nil)
    try? await UNUserNotificationCenter.current().add(request)
  }

  /// 保存开启通知的规则时预请求系统通知权限，避免首次命中时才弹授权。
  func requestNotificationAuthorizationIfNeeded(for rules: [NativeCustomRule]) {
    guard rules.contains(where: { $0.notify == true }) else { return }
    Task { _ = await ensureNotificationAuthorization() }
  }

  private static func notificationStatusValue(_ status: UNAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "authorized"
    case .provisional: return "provisional"
    case .denied: return "denied"
    case .notDetermined: return "notDetermined"
    @unknown default: return "unknown"
    }
  }

  private func applyNotificationStatus(_ status: UNAuthorizationStatus) {
    notificationPermissionStatus = Self.notificationStatusValue(status)
    notificationAuthorized = status == .authorized || status == .provisional
  }

  /// 刷新系统通知授权状态（设置页显示；iOS/macOS 通知被拒绝后系统不会再弹授权框，只能去系统设置重新开启）。
  func refreshNotificationPermissionStatus() async {
    let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    applyNotificationStatus(status)
  }

  /// 设置页「请求授权 / 重新授权」：未决定时弹出系统授权框；已被拒绝时直接打开系统通知设置让用户手动重新开启。
  func requestNotificationPermission() {
    Task {
      let center = UNUserNotificationCenter.current()
      let status = await center.notificationSettings().authorizationStatus
      if status == .notDetermined {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
      } else if status == .denied {
        openSystemNotificationSettings()
      }
      await refreshNotificationPermissionStatus()
    }
  }

  /// 打开系统「通知」设置页（Bix 的系统通知开关与规则命中通知共用同一个权限）。
  func openSystemNotificationSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
      NSWorkspace.shared.open(url)
    }
  }

  private func ensureNotificationAuthorization() async -> Bool {
    let center = UNUserNotificationCenter.current()
    let status = await center.notificationSettings().authorizationStatus
    applyNotificationStatus(status)
    if status == .authorized || status == .provisional { return true }
    guard status == .notDetermined else { return false }
    do {
      let granted = try await center.requestAuthorization(options: [.alert, .sound])
      notificationAuthorized = granted
      await refreshNotificationPermissionStatus()
      return granted
    } catch {
      return false
    }
  }

  /// 按需解析当前配置的离线拓扑；同一配置版本只解析一次，不常驻原始 YAML。
  func ensureOfflinePreview() {
    guard let profile = activeProfile else {
      offlinePreview = nil
      offlinePreviewKey = nil
      return
    }
    let key = "\(profile.id)|\(profile.revision)"
    guard offlinePreviewKey != key || offlinePreview == nil else { return }
    offlinePreviewKey = key
    let ruleConfig = NativeCustomRuleConfig.applying(customRules: customRules, to: profile.config)
    let chainCompiled = NativeProxyChainCompiler.compile(
      chains: proxyChainsByProfile[profile.id] ?? [], ownerProfileId: profile.id,
      profiles: profiles, chainsByProfile: proxyChainsByProfile, config: ruleConfig
    )
    chainCompileIssues = chainCompiled.failures
    offlinePreview = OfflinePreviewParser.parse(config: chainCompiled.config)
  }

  /// 将离线预览按用户的预选投影为与内核快照相同形状的策略组（停止态使用）。
  var offlineProjectedGroups: [NativeProxyGroup] {
    guard let preview = offlinePreview else { return [] }
    let profileId = activeProfile?.id ?? ""
    let selections = offlineSelections[profileId] ?? [:]
    return preview.groups.map { group in
      var copy = group
      let desired = selections[group.name]
      if let desired, group.selectable == true, group.all?.contains(desired) == true {
        copy.now = desired
      } else if group.selectable == true, (group.type == "Selector" || group.type == "URLTest" || group.type == "Fallback") {
        copy.now = group.type == "Selector" ? (group.all?.first ?? "") : ""
      } else {
        copy.now = ""
      }
      return copy
    }
  }

  var offlineProviderPending: Bool { offlinePreview?.providerPending == true }

  /// 停止态在节点页/菜单侧栏选中节点：只记录预选，连接时再交给内核应用。
  func selectOfflineNode(group: String, node: String) {
    guard mode != "direct" else {
      notify(.directModeBlocked, "当前为直连模式，不使用策略组；请先切换到规则或全局模式")
      return
    }
    guard let profile = activeProfile else { return }
    var selections = offlineSelections[profile.id] ?? [:]
    selections[group] = node
    offlineSelections[profile.id] = selections
    persistOfflineSelections()
    logEvent("已预选 \(node)，连接后生效")
  }

  private func rememberLiveSelection(profileId: String, group: String, node: String) {
    var selections = offlineSelections[profileId] ?? [:]
    selections[group] = node
    offlineSelections[profileId] = selections
    persistOfflineSelections()
  }

  // MARK: - 自启动

  func refreshStartup() {
    let status = SMAppService.mainApp.status
    startupEnabled = status == .enabled
    startupRequiresApproval = status == .requiresApproval
  }

  func setStartup(_ enabled: Bool) {
    Task { await applyStartup(enabled) }
  }

  private func applyStartup(_ enabled: Bool) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let service = SMAppService.mainApp
      if enabled {
        if service.status != .enabled { try service.register() }
      } else if service.status != .notRegistered {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
          service.unregister(completionHandler: { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: ()) }
          })
        }
      }
    } catch {
      notify(.startupToggleFailed, "设置自启动失败：\(describe(error))")
    }
    refreshStartup()
  }

  // MARK: - 节点测速（core.delay，批量限并发；详见 NodeLatency.swift）

  /// 校验并保存测速设置；返回错误文案，nil 表示已保存。
  func saveNodeTestSettings(url: String, timeout: String) -> String? {
    let normalized = NodeLatencyDefaults.normalizeSettings(url: url, timeout: timeout)
    if let error = normalized.error { return error }
    latencyTestURL = normalized.url
    latencyTestTimeoutMs = normalized.timeoutMs
    UserDefaults.standard.set(["url": normalized.url, "timeoutMs": normalized.timeoutMs], forKey: nodeTestSettingsKey)
    logEvent("测速设置已保存：超时 \(normalized.timeoutMs) ms")
    return nil
  }

  private func persistNodeLatencies() {
    saveSecureValue(nodeLatenciesByProfile, secureKey: "secure." + nodeLatencyCacheKey, legacyDefaultKey: nodeLatencyCacheKey)
  }

  /// 当前订阅所有可测速的真实节点名（排除信息伪节点与链式辅助节点）。
  var testableNodeNames: [String] {
    var names: [String] = []
    var seen = Set<String>()
    if let nodes = snapshot?.nodes {
      for node in nodes {
        guard let name = node.name, NodeLatencyDefaults.isTestableNode(name), seen.insert(name).inserted else { continue }
        names.append(name)
      }
    } else {
      let groups = isRunning ? groups : offlineProjectedGroups
      for group in groups {
        for name in group.nodeNames where NodeLatencyDefaults.isTestableNode(name) && seen.insert(name).inserted { names.append(name) }
      }
    }
    return names
  }

  private var latencyCacheKeyForCurrentProfile: (profileId: String, revision: String)? {
    guard let profile = activeProfile, !profile.revision.isEmpty else { return nil }
    return (profile.id, profile.revision)
  }

  private func validLatencyResult(for name: String) -> NativeNodeLatency? {
    guard let key = latencyCacheKeyForCurrentProfile, let result = nodeLatenciesByProfile[key.profileId]?[name] else { return nil }
    guard result.revision == key.revision, result.url == latencyTestURL, result.timeoutMs == latencyTestTimeoutMs else { return nil }
    return result
  }

  private var protocolByNameCache: [String: String] = [:]
  private var protocolByNameCacheKey = ""

  /// 节点名 → 原始协议 type：运行快照优先，其次策略组成员与离线预览节点。
  /// 单次线性构建字典并按拓扑/预览版本缓存，避免节点页与菜单每次重绘都重新遍历全部节点。
  func nodeProtocolsByName() -> [String: String] {
    let key = "\(snapshot?.instanceId ?? "")|\(snapshot?.revision ?? "")|\(snapshot?.nodes?.count ?? 0)|\(snapshot?.groups?.count ?? 0)|\(isRunning)|\(offlinePreviewKey ?? "")|\(profiles.count)"
    if key == protocolByNameCacheKey { return protocolByNameCache }
    var result: [String: String] = [:]
    for node in snapshot?.nodes ?? [] {
      guard let name = node.name, let type = node.type, !type.isEmpty, result[name] == nil else { continue }
      result[name] = type
    }
    let groupList = isRunning ? groups : offlineProjectedGroups
    for group in groupList {
      for member in group.members ?? [] where (member.kind ?? "node") == "node" {
        guard let type = member.type, !type.isEmpty, result[member.name] == nil else { continue }
        result[member.name] = type
      }
    }
    for node in offlinePreview?.nodes ?? [] where result[node.name] == nil && !node.type.isEmpty {
      result[node.name] = node.type
    }
    protocolByNameCache = result
    protocolByNameCacheKey = key
    return result
  }

  func latencyState(for name: String) -> NodeLatencyState {
    if latencyTestingNodes.contains(name) { return .testing }
    guard let result = validLatencyResult(for: name) else { return .untested }
    if result.failed { return .failed(result.message) }
    if let delay = result.delayMs { return .success(delay) }
    return .untested
  }

  /// 自动健康探测：内核已接管（系统代理或 TUN 开启）且处于规则/全局模式时，
  /// 连接或切换节点后立即探测所选节点一次，之后按设置间隔（默认 1 分钟，最低 1 分钟）复测；不占用手动批量测速的进度状态。
  private func maybeAutoProbeSelectedNode() {
    guard isRunning, !busy, !isChanging, mode != "direct", kernelConnected,
          !latencyBatchRunning, !autoNodeProbeRunning else { return }
    guard let node = selectedStatusNodeName, !Self.directLikeNodeNames.contains(node.uppercased()) else { return }
    guard let profileId = snapshot?.profileId, !profileId.isEmpty,
          let revision = snapshot?.revision, !revision.isEmpty,
          let instanceId = snapshot?.instanceId, !instanceId.isEmpty else { return }
    let key = "\(profileId)|\(revision)|\(instanceId)|\(node)|\(latencyTestURL)|\(latencyTestTimeoutMs)"
    let now = Date()
    if key == lastAutoNodeProbeKey, now.timeIntervalSince(lastAutoNodeProbeAt) < autoNodeProbeInterval { return }
    lastAutoNodeProbeKey = key
    lastAutoNodeProbeAt = now
    autoNodeProbeRunning = true
    let url = latencyTestURL
    let timeout = latencyTestTimeoutMs
    Task { [weak self] in
      let result = await NativeNodeLatencyTester.measure(name: node, profileId: profileId, revision: revision, instanceId: instanceId, url: url, timeoutMs: timeout)
      guard let self else { return }
      self.autoNodeProbeRunning = false
      guard self.latencyScopeIsCurrent(profileId: profileId, revision: revision, instanceId: instanceId) else { return }
      // 自动与手动测速结果互相覆盖是预期行为：谁最后完成谁生效；只拒绝比现有结果更旧的返回值。
      if let existing = self.nodeLatenciesByProfile[profileId]?[node], existing.testedAt > result.testedAt { return }
      // 只更新内存中的测速缓存，不写入手动测速进度/提示；状态灯随 nodeLatenciesByProfile 实时刷新。
      var map = self.nodeLatenciesByProfile[profileId] ?? [:]
      map[node] = result
      self.nodeLatenciesByProfile[profileId] = map
    }
  }

  func testAllNodeLatencies() { testNodeLatencies(names: testableNodeNames) }

  /// 批量测速入口：连接中才可执行；限制并发，结果只回填到发起时的订阅/revision/实例，避免串到新配置。
  func testNodeLatencies(names requested: [String]) {
    guard isRunning, let revision = snapshot?.revision, !revision.isEmpty,
          let instanceId = snapshot?.instanceId, !instanceId.isEmpty,
          let profileId = snapshot?.profileId, !profileId.isEmpty else {
      notify(.latencyBlocked, "请先连接后再进行节点测速")
      return
    }
    guard !latencyBatchRunning else { return }
    var seen = Set<String>()
    let names = requested.filter { NodeLatencyDefaults.isTestableNode($0) && seen.insert($0).inserted }
    guard !names.isEmpty else { notify(.latencyBlocked, "当前没有可测速的节点"); return }
    let url = latencyTestURL
    let timeout = latencyTestTimeoutMs
    latencyBatchRunning = true
    latencyBatchTotal = names.count
    latencyBatchDone = 0
    latencyTestingNodes = Set(names)

    Task { [weak self] in
      await withTaskGroup(of: (String, NativeNodeLatency).self) { group in
        var nextIndex = 0
        let initial = min(NodeLatencyDefaults.concurrency, names.count)
        while nextIndex < initial {
          let node = names[nextIndex]; nextIndex += 1
          group.addTask { (node, await NativeNodeLatencyTester.measure(name: node, profileId: profileId, revision: revision, instanceId: instanceId, url: url, timeoutMs: timeout)) }
        }
        while let (node, result) = await group.next() {
          let scopeIsCurrent = await self?.recordLatencyResult(result, node: node, profileId: profileId, revision: revision, instanceId: instanceId) ?? false
          if nextIndex < names.count, scopeIsCurrent {
            let next = names[nextIndex]; nextIndex += 1
            group.addTask { (next, await NativeNodeLatencyTester.measure(name: next, profileId: profileId, revision: revision, instanceId: instanceId, url: url, timeoutMs: timeout)) }
          }
        }
      }
      await self?.finishLatencyBatch(names: names, profileId: profileId, revision: revision, instanceId: instanceId)
    }
  }

  private func latencyScopeIsCurrent(profileId: String, revision: String, instanceId: String) -> Bool {
    isRunning && snapshot?.profileId == profileId && snapshot?.revision == revision && snapshot?.instanceId == instanceId
  }

  /// 仅在发起批次时的订阅/revision/实例仍有效时回填结果；返回批次是否仍可继续派发。
  private func recordLatencyResult(_ result: NativeNodeLatency, node: String, profileId: String, revision: String, instanceId: String) -> Bool {
    guard latencyScopeIsCurrent(profileId: profileId, revision: revision, instanceId: instanceId) else { return false }
    var map = nodeLatenciesByProfile[profileId] ?? [:]
    map[node] = result
    nodeLatenciesByProfile[profileId] = map
    latencyBatchDone += 1
    latencyTestingNodes.remove(node)
    return true
  }

  private func finishLatencyBatch(names: [String], profileId: String, revision: String, instanceId: String) {
    latencyTestingNodes = []
    latencyBatchRunning = false
    persistNodeLatencies()
    guard latencyScopeIsCurrent(profileId: profileId, revision: revision, instanceId: instanceId) else { return }
    let results = names.compactMap { nodeLatenciesByProfile[profileId]?[$0] }
    let success = results.filter { !$0.failed && $0.delayMs != nil }.count
    let failed = results.count - success
    let message = "节点测速完成：成功 \(success) 个，失败 \(failed) 个"
    if failed > 0 {
      notify(.latencySummaryFailures, message)
    } else {
      logEvent(message)
    }
  }

  // MARK: - 复制命令与提示

  func copyTerminalCommand() {
    guard let command = terminalCommand else {
      notify(.miscBlocked, "请先连接，并确认未开启 TUN 模式且本机端口可用")
      return
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(command, forType: .string)
    logEvent("已复制终端代理命令")
  }

  private static func isImportantMessage(_ text: String) -> Bool {
    let keys = ["失败", "错误", "无法", "未确认", "未生效", "过期", "无效", "不可用", "异常", "不支持", "未获得", "未授权", "拒绝", "请先", "签名"]
    return keys.contains { text.contains($0) }
  }

  /// 通知项：事件一律写入运行日志；该项开关开启（且通知权限可用）时才发系统通知，
  /// 系统通知不可用时退回右上角应用内提示。开关关闭时只留日志，不占任何界面。
  func notify(_ item: NoticeItem, _ text: String) {
    logEvent(text, level: "warning")
    guard noticeSettings[item.id] ?? true else { return }
    deliverNotice(text)
  }

  /// 静默事件（同步成功、复制成功等）：只写入运行日志，不发系统通知、不占界面提示。
  func logEvent(_ text: String, level: String = "info") {
    Task { [weak self] in
      guard let self else { return }
      _ = try? await self.vpn.request("logs.append", ["level": level, "message": text])
    }
  }

  func noticeEnabled(_ id: String) -> Bool { noticeSettings[id] ?? true }

  func setNoticeEnabled(_ id: String, _ enabled: Bool) {
    noticeSettings[id] = enabled
    UserDefaults.standard.set(noticeSettings, forKey: noticeSettingsKey)
  }

  private func deliverNotice(_ text: String) {
    toastTask?.cancel()
    toast = text
    toastIsError = Self.isImportantMessage(text)
    let important = toastIsError
    Task { [weak self] in
      guard let self else { return }
      let delivered = await self.deliverSystemNotice(text: text, important: important)
      if !delivered { FallbackNoticePresenter.shared.show(text: text, isError: important) }
    }
    let nanoseconds: UInt64 = toastIsError ? 8_000_000_000 : 4_000_000_000
    toastTask = Task { [weak self] in
      do { try await Task.sleep(nanoseconds: nanoseconds) } catch { return }
      guard !Task.isCancelled else { return }
      if self?.toast == text { self?.toast = nil; self?.toastIsError = false }
    }
  }

  /// 发送一条与规则命中同款的系统通知；返回是否成功提交到通知中心（权限不可用或提交失败返回 false）。
  private func deliverSystemNotice(text: String, important: Bool) async -> Bool {
    guard await ensureNotificationAuthorization() else { return false }
    let content = UNMutableNotificationContent()
    content.title = "Bix"
    content.body = String(text.prefix(400))
    if important { content.sound = .default }
    let identifier = "notice-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))"
    do {
      try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
      return true
    } catch {
      return false
    }
  }

  func dismissToast() {
    toastTask?.cancel()
    toastTask = nil
    toast = nil
    toastIsError = false
    FallbackNoticePresenter.shared.dismiss()
  }

  private func describe(_ error: Error) -> String {
    if let native = error as? NodexNativeError { return native.message }
    return error.localizedDescription
  }
}

struct NativeTrafficResult: Decodable {
  var retentionDays: Int?
  var today: String?
  var rows: [NativeTrafficDay]?
  /// 本地仍保有流量记录的订阅标识（含已删除订阅）。
  var profiles: [String]?
  var breakdown: NativeTrafficBreakdown?
}

struct NativeTrafficDay: Decodable {
  var date: String
  var upload: Int64?
  var download: Int64?
}

struct NativeTrafficBreakdown: Decodable {
  var kind: String?
  var days: Int?
  var page: Int?
  var pageSize: Int?
  var total: Int?
  var rows: [NativeTrafficBreakdownRow]?
}

struct NativeTrafficBreakdownRow: Decodable, Identifiable {
  var name: String
  var label: String?
  var other: Bool?
  var upload: Int64?
  var download: Int64?
  var id: String { name }
}


struct NativeLogPage: Decodable {
  var rows: [NativeLogRecord]?
  var through: UInt64?
  var next: UInt64?
  var more: Bool?
}


/// 账号订阅的绑定信息：登录成功后从服务器取得并写入订阅记录，用于识别同一账号、防止串号。
struct AccountBinding {
  /// 站点 origin + "#" + 账号 id（账号 id 来自登录响应，不可修改）。
  var key: String
  /// 账号显示名（用户名/邮箱），仅用于展示。
  var name: String?
  /// 面板站点 origin，例如 https://flybit.vip
  var site: String

  /// 提示里展示的账号名：优先显示名，没有则显示账号 id。
  var label: String {
    if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
    return key.components(separatedBy: "#").last ?? key
  }
}

/// 订阅导入的结果：导入到的订阅，以及本次是新增、命中已有订阅，还是命中了已绑定账号的账号订阅。
struct SubscriptionImportResult {
  var profile: NativeStoredProfile
  /// 本次是否新建了订阅（否则是更新已有订阅）。
  var created: Bool
  /// 命中已有账号订阅：只同步配置，保留它原来的来源与账号绑定（手动导入撞到账号订阅，或账号登录撞到别的账号）。
  var keptExistingBinding: Bool
}

struct SubscriptionImportError: LocalizedError {
  let message: String
  /// 只有下载/解析/账户取链接失败才算同步失败；链接冲突、参数校验、本地存储读写不算。
  var isSyncFailure: Bool = true
  var errorDescription: String? { message }
}
