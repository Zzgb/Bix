import CFNetwork
import Foundation
#if !NODEX_STANDALONE_TUN
import NetworkExtension
#if os(macOS)
import CryptoKit
import SystemExtensions
#endif

/// 所有偏好和连接状态变化交给系统 VPN；请求超时只报错，不自动停止活动扩展。
@MainActor
final class NodexVPNController {
  static let shared = NodexVPNController()
  private let store = NodexSecureStore()
  private let validator = NodexRuntime()
  private let management = DispatchQueue(label: "nodex.apple.preferences")
  private let mitmHost = NodexLocalMitm()
  private var manager: NETunnelProviderManager?
  private var preferencesLoaded = false
  private var epoch = UInt64(Date().timeIntervalSince1970 * 1000) * 1000
  private var lastGeneration: UInt64 = 0
  private var tunnelSnapshotRequest: UInt64 = 0
  private var latestTunnelSnapshot: UInt64 = 0
  private var lastTunnelInstanceId: String?
  private var acceptedAt: Date?
  private var providerUnreadableSince: Date?
  private let configKey = "nodex.tunnel.config.v1"
  private var changingConnection = false
#if os(macOS)
  private let systemExtension = NodexMacSystemExtension()
  private let routeModeKey = "nodex.tunnel.route-mode.v1"
  private var savedMode: String?

  // macOS 的系统扩展使用独立目录。宿主以最后确认运行的模式为准，也覆盖回执超时的情况。
  private func persistMode(_ mode: String) throws {
    guard mode != savedMode else { return }
    try store.write(routeModeKey, value: ["mode": mode])
    savedMode = mode
  }
#endif

  #if os(iOS)
  // 应用内操作和系统 VPN 面板的变化也要刷新控制中心；观察系统事件，无需常驻轮询。
  private init() {
    _ = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { _ in
      NodexControlRefresh.reload()
    }
  }

  /// 只有尚未授权或授权已撤销时，桌面按钮才需要用户进入前台处理系统弹窗。
  func widgetNeedsVpnPermission() async throws -> Bool {
    let current = try await loadManager(refresh: true)
    return current?.isEnabled != true
  }

  /// 小组件读取系统保存的连接状态，不依赖隧道扩展已经能够响应消息。
  func controlState(id: String, enabled: Bool) async throws -> String {
    try checkControlRequest(id, enabled: enabled)
    let current = try await loadManager(refresh: true)
    try checkControlRequest(id, enabled: enabled)
    switch current?.connection.status {
    case .connected: return "connected"
    case .connecting, .reasserting: return "connecting"
    case .disconnecting: return "disconnecting"
    default: return "disconnected"
    }
  }

  /// 启动请求被受理时系统可能仍在建链，回报给小组件前核实真实的最终状态。
  func confirmSystemConnection(_ enabled: Bool, id: String) async throws {
    let manager = try await loadManager()
    for _ in 0..<300 {
      try checkControlRequest(id, enabled: enabled)
      let status = manager?.connection.status ?? .disconnected
      if enabled && (status == .connected || status == .reasserting) { return }
      if !enabled && (status == .disconnected || status == .invalid) { return }
      if enabled && (status == .disconnected || status == .invalid),
        let saved = try store.read("nodex.tunnel.last-error") as? [String: Any],
        let message = saved["message"] as? String {
        throw NodexNativeError(code: "CONTROL_START", message: message)
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    throw NodexNativeError(code: "CONTROL_TIMEOUT", message: "系统尚未确认 VPN 状态，请在 Nodex 查看连接结果")
  }
  #endif

  /// 普通界面调用没有控制请求 ID。系统请求必须仍在本进程中有效，超时或取消后到达的
  /// JS 命令不能停止新的隧道，也不能在用户稍后关掉连接之后再启动 VPN。
  private func checkControlRequest(_ id: Any?, enabled: Bool) throws {
    guard let id else { return }
    #if os(iOS)
    if let token = id as? String, NodexControlRequests.shared.accepts(token, enabled: enabled) { return }
    #endif
    throw NodexNativeError(code: "CONTROL_EXPIRED", message: "本次控制中心操作已结束")
  }

  private func loadManager(refresh: Bool = false) async throws -> NETunnelProviderManager? {
    if preferencesLoaded && !refresh { return manager }
    let managers: [NETunnelProviderManager] = try await withCheckedThrowingContinuation { continuation in
      NETunnelProviderManager.loadAllFromPreferences { list, error in
        if let error = error { continuation.resume(throwing: error) }
        else { continuation.resume(returning: list ?? []) }
      }
    }
    manager = managers.first { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == NodexAppleConfiguration.providerIdentifier }
    preferencesLoaded = true
    return manager
  }

  private func saveManager(_ target: NETunnelProviderManager) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      target.saveToPreferences { error in
        if let error = error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }

  private func reloadManager(_ target: NETunnelProviderManager) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      target.loadFromPreferences { error in
        if let error = error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }

  private func storedConfigKey(_ target: NETunnelProviderManager?) -> String {
    (target?.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["candidateKey"] as? String ?? configKey
  }

  private func generation(_ native: UInt64? = nil) -> UInt64 {
    if let native = native {
      if native < lastGeneration { epoch += 1_000_000 }
      lastGeneration = native
    }
    return epoch + lastGeneration
  }

  private func capabilities() -> [String: Bool] {
    // 系统 Packet Tunnel 不提供桌面系统代理、局域网监听或独立 TUN 开关。
    var result = ["systemProxy": false, "tun": false, "lan": false, "fileImport": true,
      "packetFlow": validator.available, "previewDelayBatch": validator.available]
    #if os(macOS)
    result["startup"] = true
    #endif
    return result
  }

  // 轮询按需省略拓扑和连接，内部启停、恢复等调用仍使用完整快照。
  func snapshot(_ options: [String: Any] = [:]) async throws -> [String: Any] {
    var current = try await loadManager()
    var status = current?.connection.status ?? .disconnected
    #if os(iOS)
    let canReadCore = status == .connected
    #else
    let canReadCore = status == .connected || status == .reasserting
    #endif
    let snapshotRequest = tunnelSnapshotRequest &+ 1
    tunnelSnapshotRequest = snapshotRequest
    var live: [String: Any]?
    if canReadCore, let target = current {
      do {
        live = try await providerRequest("core.snapshot", options, on: target) as? [String: Any]
      } catch let error as NodexNativeError where error.code == "PROVIDER_UNAVAILABLE" {
        // 小组件唤醒时系统可能已替换会话，仅重新读取状态，不重放启停命令。
        current = try await loadManager(refresh: true)
        status = current?.connection.status ?? .disconnected
        if status == .connected && providerUnreadableSince == nil { providerUnreadableSince = Date() }
      }
    }
    if var value = live {
      if snapshotRequest > latestTunnelSnapshot {
        // 扩展的 RPC 可乱序返回，迟到的旧实例不能覆盖最新连接的身份。
        latestTunnelSnapshot = snapshotRequest
        if let instanceId = value["instanceId"] as? String, !instanceId.isEmpty {
          lastTunnelInstanceId = instanceId
        }
        value["generation"] = generation((value["generation"] as? NSNumber)?.uint64Value ?? 0)
        #if os(macOS)
        if value["state"] as? String == "running", let mode = value["mode"] as? String,
          ["rule", "global", "direct"].contains(mode) { try? persistMode(mode) }
        #endif
        acceptedAt = nil
        providerUnreadableSince = nil
      } else {
        value["generation"] = generation()
      }
      applyHostFields(to: &value)
      if value["state"] as? String != "running" {
        value["state"] = "error"
        value["lastError"] = "系统隧道已建立，但内核尚未就绪"
      }
      return value
    }
    if status != .connected { providerUnreadableSince = nil }
    var state = status == .connecting || status == .reasserting || status == .connected ? "starting" : status == .disconnecting ? "stopping" : "stopped"
    if status == .disconnected, let acceptedAt = acceptedAt, Date().timeIntervalSince(acceptedAt) < 1 { state = "starting" }
    var mode = NodexRuntime.savedTunnelMode()
    #if os(macOS)
    if let saved = try? store.read(routeModeKey) as? [String: String], let lastMode = saved["mode"] { mode = lastMode }
    if state == "stopped", acceptedAt != nil, let current {
      acceptedAt = nil
      let error: Error? = await withCheckedContinuation { continuation in
        current.connection.fetchLastDisconnectError { continuation.resume(returning: $0) }
      }
      if let error {
        let native = error as NSError
        let message = native.domain == "app.nodex.PacketTunnel" ? native.localizedDescription
          : "macOS 网络扩展连接失败（错误代码 \(native.code)）"
        try? store.write("nodex.tunnel.last-error", value: ["message": message])
      }
    }
    #endif
    var result: [String: Any] = ["state": state, "generation": generation(), "mode": mode,
      "revision": "", "startedAt": "", "dnsListen": "",
      "systemProxy": false, "tun": false, "allowLan": false, "port": 7890,
      "up": 0, "down": 0, "uploadTotal": 0, "downloadTotal": 0, "upPeak": 0, "downPeak": 0,
      "memory": 0, "groups": [], "nodes": [], "connections": [], "capabilities": capabilities()]
    #if os(macOS)
    if let bytes = NodexProcessMemory.residentBytes { result["applicationMemory"] = bytes }
    #endif
    // 隧道停机后，宿主仍用最后确认的实例标识报告状态，前端才能接收断开和重连中的快照。
    if let lastTunnelInstanceId { result["instanceId"] = lastTunnelInstanceId }
    if status == .connected, let since = providerUnreadableSince, Date().timeIntervalSince(since) >= 5 {
      result["state"] = "error"
      result["lastError"] = "系统 VPN 已连接，但隧道进程持续没有响应。可断开后重新连接。"
    }
    if state == "stopped", let error = try? store.read("nodex.tunnel.last-error") as? [String: Any],
      let message = error["message"] as? String, !message.isEmpty {
      result["state"] = "error"
      result["lastError"] = message
    }
    return result
  }

  func validate(_ payload: [String: Any]) async throws -> Any {
    let runtime = validator
    // YAML/规则校验不占用主线程，也不在宿主进程启动转发监听。
    return try await Task.detached(priority: .userInitiated) {
      try runtime.initialize(role: "validation")
      try NodexSettings.restoreDesired(runtime, store: NodexSecureStore())
      return try runtime.invoke("core.validate", payload: payload)
    }.value
  }

  func start(_ source: [String: Any]) async throws -> Any {
    do { return try await startConnection(source) }
    catch { throw NodexVPNPermission.connectionError(error) }
  }

  private func startConnection(_ source: [String: Any]) async throws -> Any {
    #if os(macOS) && NODEX_LOCAL_CHECK
    if NodexAppleConfiguration.isLocalCheck {
      throw NodexNativeError(code: "LOCAL_CHECK_VPN", message: "本机检查版可使用本地设置，VPN 需要安装完成 Apple 签名的正式版本")
    }
    #endif
    guard !changingConnection else { throw NodexNativeError(code: "VPN_BUSY", message: "系统正在切换连接，请稍后重试") }
    changingConnection = true
    defer { changingConnection = false }
    var payload = source
    let controlId = payload.removeValue(forKey: "controlTileId")
    try checkControlRequest(controlId, enabled: true)
    let expectedRevision = (payload["refreshRevision"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let switching = payload["switchProfile"] as? Bool == true
    let tryHotReload = switching && expectedRevision != nil
    if !tryHotReload { _ = try await validate(payload) }
    #if os(iOS)
    // 系统设置也能修改 VPN 配置，执行启停前读取当前偏好，避免写回旧版本。
    let current = try await loadManager(refresh: true)
    #else
    let current = try await loadManager()
    #endif
    let status = current?.connection.status
    try checkControlRequest(controlId, enabled: true)
    // 旧连接只能在系统确实空闲时恢复，不能抢占已由用户建立的其他 VPN 会话。
    if payload.removeValue(forKey: "restoreIfStopped") as? Bool == true,
      let status, status != .disconnected && status != .invalid {
      throw NodexNativeError(code: "PROFILE_CHANGED", message: "连接状态已改变，未覆盖当前连接")
    }
    if controlId != nil, status == .connected || status == .connecting || status == .reasserting {
      return try await snapshot()
    }
    if expectedRevision != nil && status != .connected && status != .reasserting {
      throw NodexNativeError(code: "PROFILE_CHANGED", message: "运行配置已改变，未应用过期的订阅刷新")
    }
    if status == .connected || status == .connecting || status == .reasserting {
      if tryHotReload, let current, status == .connected || status == .reasserting {
        do {
          try await reloadProfile(payload, on: current)
          return try await snapshot()
        } catch let error as NodexNativeError where ["HOT_RELOAD_UNAVAILABLE", "UNSUPPORTED_OPERATION"].contains(error.code) {
          // 旧扩展或需要变更系统 VPN 参数的配置仍走系统重连。普通错误保留原隧道。
        }
      }
      let live = try await request("core.snapshot", [:]) as? [String: Any] ?? [:]
      if let expectedRevision, live["revision"] as? String != expectedRevision {
        throw NodexNativeError(code: "PROFILE_CHANGED", message: "运行配置已改变，未应用过期的订阅刷新")
      }
      let preferences = try await settings("settings.get", [:]) as? [String: Any] ?? [:]
      if !switching, let expected = payload["revision"] as? String, live["revision"] as? String == expected,
        preferences["requiresReconnect"] as? Bool != true { return try await snapshot() }
      guard payload["confirmReconnect"] as? Bool == true else {
        throw NodexNativeError(code: "CONFIRM_RECONNECT", message: "应用该配置需要重新建立系统隧道，请先确认")
      }
    }
    if tryHotReload { _ = try await validate(payload) }
    guard !NodexAppleConfiguration.providerIdentifier.isEmpty else {
      throw NodexNativeError(code: "PROVIDER_NOT_CONFIGURED", message: "Packet Tunnel 扩展标识尚未配置")
    }
    #if os(macOS)
    // 先完成系统扩展授权，再保存 VPN 偏好。待授权时保留当前连接。
    try await systemExtension.activate(NodexAppleConfiguration.providerIdentifier)
    #endif
    // 新候选配置通过校验并加密保存前，当前连接保持运行。
    let preferences = try await settings("settings.get", [:]) as? [String: Any] ?? [:]
    try checkControlRequest(controlId, enabled: true)
    let launchSettings = try NodexSettings.syncPayload(preferences)
    // 冷启动没有可供比较的运行版本，版本校验仅适用于热更新。
    payload.removeValue(forKey: "refreshRevision")
    #if os(iOS)
    // 交替使用两个候选槽，系统恢复旧连接时仍可读取对应偏好和订阅。
    let oldKey = storedConfigKey(current)
    let candidateKey = oldKey == configKey + ".a" ? configKey + ".b" : configKey + ".a"
    let recoveryId = UUID().uuidString
    payload["launchSettings"] = launchSettings
    payload["recoveryId"] = recoveryId
    try store.write(candidateKey, value: payload)
    let replacesSession = current?.isOnDemandEnabled == true || status == .disconnecting
    let startOptions: [String: NSObject] = ["candidateKey": candidateKey as NSString, "recoveryId": recoveryId as NSString]
    #else
    let candidateKey = configKey
    if let saved = try? store.read(routeModeKey) as? [String: String],
      let mode = saved["mode"], ["rule", "global", "direct"].contains(mode) {
      payload["mode"] = mode
    }
    let oldScope = scopedTunnel(current)
    let scope = oldScope ?? UUID().uuidString
    let launch = try NodexMacTunnelLaunch(scope: scope, payload: payload, settings: launchSettings)
    let live = status == .connected || status == .connecting || status == .reasserting
    // 活动系统扩展先接收新候选，IPC 失败时无需中止原连接。
    let staged = live && oldScope != nil
    if staged, let current { try await stage(launch, on: current) }
    try store.write(candidateKey, value: payload)
    let replacesSession = false
    let startOptions = launch.options
    #endif
    if replacesSession || status == .connected || status == .connecting || status == .reasserting {
      try await stopConnection(clearError: false)
    }
    let target = current ?? NETunnelProviderManager()
    let proto = NETunnelProviderProtocol()
    proto.providerBundleIdentifier = NodexAppleConfiguration.providerIdentifier
    proto.serverAddress = "Nodex"
    #if os(iOS)
    var providerConfiguration = ["appGroup": NodexAppleConfiguration.group, "candidateKey": candidateKey]
    providerConfiguration["recoveryId"] = recoveryId
    proto.disconnectOnSleep = false
    // 应用可被系统挂起，只有 Network Extension 能在随后出现网络流量时重建隧道。
    target.onDemandRules = [NEOnDemandRuleConnect()]
    target.isOnDemandEnabled = true
    #else
    // 系统 VPN 配置只保存实例标识；加密正文和密钥走独立的系统 IPC。
    let providerConfiguration = [NodexMacTunnelHandoff.scopeKey: scope]
    #endif
    proto.providerConfiguration = providerConfiguration
    target.protocolConfiguration = proto
    target.localizedDescription = "Nodex"
    target.isEnabled = true
    try checkControlRequest(controlId, enabled: true)
    try store.remove("nodex.tunnel.last-error")
    #if os(iOS)
    var savedPreferences = false
    #endif
    do {
      try await saveManager(target)
      #if os(iOS)
      savedPreferences = true
      #endif
      try await reloadManager(target)
      manager = target
      #if os(macOS)
      if !staged { try await stage(launch, on: target) }
      #endif
      try checkControlRequest(controlId, enabled: true)
      // 启用按需连接后，系统可能已经响应流量并发起同一候选。正在建立时不重复启动。
      let status = target.connection.status
      if status != .connecting && status != .connected && status != .reasserting {
        do { try target.connection.startVPNTunnel(options: startOptions) }
        catch {
          let actual = target.connection.status
          if actual != .connecting && actual != .connected && actual != .reasserting { throw error }
        }
      }
    } catch {
      #if os(iOS)
      if savedPreferences {
        try? store.write(NodexAppleConfiguration.recoveryBlockedKey, value: ["id": recoveryId])
        target.isOnDemandEnabled = false
        try? await saveManager(target)
        target.connection.stopVPNTunnel()
      }
      #endif
      preferencesLoaded = false
      throw error
    }
    acceptedAt = Date()
    return try await snapshot()
  }

  private func reloadProfile(_ payload: [String: Any], on target: NETunnelProviderManager) async throws {
    #if os(iOS)
    // 订阅正文不受扩展消息大小限制。消息只携带对应加密候选的单次标识。
    let id = UUID().uuidString
    try await Task.detached(priority: .userInitiated) {
      try NodexSecureStore().write(NodexTunnelProfileReload.stagedKey, value: ["id": id, "payload": payload])
    }.value
    defer { try? store.remove(NodexTunnelProfileReload.stagedKey) }
    _ = try await providerRequest(NodexTunnelProfileReload.method, ["id": id], on: target)
    #else
    guard let scope = scopedTunnel(target) else {
      throw NodexNativeError(code: "HOT_RELOAD_UNAVAILABLE", message: "当前系统扩展需要重新连接")
    }
    let launch = try await Task.detached(priority: .userInitiated) {
      try NodexMacTunnelLaunch(scope: scope, payload: payload, settings: [:])
    }.value
    try await stage(launch, on: target)
    _ = try await providerRequest(NodexTunnelProfileReload.method, launch.reloadOptions, on: target)
    var restored = payload
    restored.removeValue(forKey: "refreshRevision")
    // 系统扩展已经确认使用新订阅。记录失败不能把已运行的选择报成失败。
    let recovery = restored, storageKey = configKey
    do {
      try await Task.detached(priority: .utility) { try NodexSecureStore().write(storageKey, value: recovery) }.value
    } catch { NSLog("Nodex 未能更新已生效的 VPN 配置记录") }
    #endif
  }

  /// 原位更新当前规则，并同步系统自动重建扩展时恢复的同版本配置。
  func setRoutingRule(_ payload: [String: Any]) async throws -> Any {
    let candidateKey = storedConfigKey(try await loadManager())
    guard let index = payload["index"] as? Int, index >= 0, let disabled = payload["disabled"] as? Bool,
      let revision = payload["revision"] as? String, !revision.isEmpty,
      let profileId = payload["profileId"] as? String, !profileId.isEmpty,
      let saved = try store.read(candidateKey) as? [String: Any], saved["revision"] as? String == revision,
      saved["profileId"] as? String == profileId else {
      throw NodexNativeError(code: "PROFILE_CHANGED", message: "内核运行配置已变化，请重新读取规则")
    }
    var candidate = saved
    var indices = Set(saved["disabledRuleIndices"] as? [Int] ?? [])
    if disabled { indices.insert(index) } else { indices.remove(index) }
    candidate["disabledRuleIndices"] = indices.sorted()
    try store.write(candidateKey, value: candidate)
    do { return try await request("core.rules.set", payload) }
    catch {
      // 仅在连接标识和规则选择均未变化时回滚，避免延迟响应覆盖新连接。
      if let latest = try store.read(candidateKey) as? [String: Any],
        latest["recoveryId"] as? String == saved["recoveryId"] as? String,
        latest["disabledRuleIndices"] as? [Int] == candidate["disabledRuleIndices"] as? [Int] {
        try store.write(candidateKey, value: saved)
      }
      throw error
    }
  }

  /// 保存覆盖只改变待应用偏好；现有扩展不会因打开设置页或重开界面而重建。
  func settings(_ method: String, _ payload: [String: Any]) async throws -> Any {
    let current = try await loadManager()
    if current?.connection.status == .connected || current?.connection.status == .reasserting {
      if method == "settings.get" {
        if let desired = try NodexSettings.desired(store) { _ = try await request("settings.sync", desired) }
        else if let saved = try store.read(NodexAppleConfiguration.settingsKey) as? [String: Any] { _ = try await request("settings.set", ["patch": saved]) }
      }
      let result = try await request(method, payload)
      if method == "settings.sync" { try store.write(NodexAppleConfiguration.desiredMirrorKey, value: payload) }
      if method == "settings.set", let envelope = result as? [String: Any], let view = envelope["settings"] as? [String: Any] {
        try store.write(NodexAppleConfiguration.settingsKey, value: NodexSettings.patch(view))
      }
      return result
    }
    let runtime = validator
    return try await withCheckedThrowingContinuation { continuation in
      management.async {
        do {
          try runtime.initialize(role: "validation")
          if method != "settings.sync" { try NodexSettings.restoreDesired(runtime, store: self.store) }
          let result = try runtime.invoke(method, payload: payload)
          if method == "settings.sync" { try self.store.write(NodexAppleConfiguration.desiredMirrorKey, value: payload) }
          if method == "settings.set", let envelope = result as? [String: Any], let view = envelope["settings"] as? [String: Any] {
            try self.store.write(NodexAppleConfiguration.settingsKey, value: NodexSettings.patch(view))
          }
          continuation.resume(returning: result)
        } catch { continuation.resume(throwing: error) }
      }
    }
  }

  @discardableResult
  func stop(clearError: Bool = true, controlId: Any? = nil) async throws -> [String: Any] {
    guard !changingConnection else { throw NodexNativeError(code: "VPN_BUSY", message: "系统正在切换连接，请稍后重试") }
    changingConnection = true
    defer { changingConnection = false }
    #if os(iOS)
    _ = try await loadManager(refresh: true)
    #endif
    return try await stopConnection(clearError: clearError, controlId: controlId)
  }

  @discardableResult
  private func stopConnection(clearError: Bool, controlId: Any? = nil) async throws -> [String: Any] {
    let current = try await loadManager()
    try checkControlRequest(controlId, enabled: false)
    #if os(iOS)
    if let current, current.isOnDemandEnabled {
      // 先取消系统自动重连资格，再停当前隧道。若系统暂时拒绝改偏好，扩展仍会拒绝重启此连接。
      let id = (current.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["recoveryId"] as? String
      var blocked = false
      if let id {
        do { try store.write(NodexAppleConfiguration.recoveryBlockedKey, value: ["id": id]); blocked = true }
        catch { NSLog("Nodex 未能记录系统 VPN 停止状态") }
      }
      current.isOnDemandEnabled = false
      do { try await saveManager(current) }
      catch {
        current.isOnDemandEnabled = true
        if !blocked { throw error }
      }
    }
    #endif
    current?.connection.stopVPNTunnel()
    acceptedAt = nil
    for _ in 0..<100 {
      let status = current?.connection.status ?? .disconnected
      if status == .disconnected || status == .invalid {
        if clearError { try store.remove("nodex.tunnel.last-error") }
        return try await snapshot()
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    throw NodexNativeError(code: "STOP_PENDING", message: "系统尚未确认隧道停止，请稍后重新查询状态")
  }

}
#endif

// 两个宿主共用系统代理和 PAC 解析。实际下载分别交给各自的连接控制器。
extension NodexVPNController {
  func downloadSubscription(_ source: [String: Any]) async throws -> Any {
    var payload = source
    payload.removeValue(forKey: "systemProxy")
    if payload["route"] as? String == "system-proxy",
      let address = payload["url"] as? String, let target = URL(string: address),
      let scheme = target.scheme, ["http", "https"].contains(scheme), target.host != nil,
      target.user == nil, target.password == nil {
      let started = ProcessInfo.processInfo.systemUptime
      let configured = payload["timeout"] as? Int ?? 0
      let timeout = (1...2_147_483_647).contains(configured) ? configured : 5_000
      let proxy = await Task.detached(priority: .userInitiated) {
        appleSubscriptionProxy(target, Double(timeout) / 1_000)
      }.value
      let remaining = timeout - Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
      guard remaining > 0 else { throw NodexNativeError(code: "SUBSCRIPTION_TIMEOUT", message: "更新订阅超时") }
      payload["timeout"] = remaining
      if let proxy { payload["systemProxy"] = proxy }
    }
    return try await diagnose("core.subscriptionDownload", payload)
  }

  func prepareRemoteRule(_ source: [String: Any]) async throws -> Any {
    var payload = source
    payload.removeValue(forKey: "systemProxy")
    // 查询系统代理前去掉规则 URL 中的用户名与密码。
    if let address = payload["url"] as? String, var target = URLComponents(string: address),
      let scheme = target.scheme, ["http", "https"].contains(scheme), target.host != nil {
      target.user = nil
      target.password = nil
      target.fragment = nil
      if let url = target.url {
        payload["systemProxy"] = await Task.detached(priority: .userInitiated) {
          appleSubscriptionProxy(url, 3)
        }.value
      }
    }
    return try await requestRemoteRule("resources.prepareRule", payload)
  }

}

#if !NODEX_STANDALONE_TUN
extension NodexVPNController {
  func requestRemoteRule(_ method: String, _ payload: [String: Any]) async throws -> Any {
    #if os(macOS)
    if let current = try await loadManager(), scopedTunnel(current) != nil {
      return try await providerRequest(method, payload, on: current)
    }
    #endif
    return try await diagnose(method, payload)
  }

  private func applyHostFields(to value: inout [String: Any]) {
    var available = value["capabilities"] as? [String: Bool] ?? [:]
    available.merge(capabilities()) { _, platform in platform }
    value["capabilities"] = available
    value["tun"] = true
    #if os(macOS)
    if let bytes = NodexProcessMemory.residentBytes { value["applicationMemory"] = bytes }
    #endif
  }

  func diagnose(_ method: String, _ payload: [String: Any]) async throws -> Any {
    // 批次属于主应用的离线内核。即使用户已重新连接也允许释放，不发送到隧道扩展。
    if method == "core.previewDelay", payload["batchAction"] as? String == "release" {
      let runtime = validator
      return try await Task.detached { try runtime.invoke(method, payload: payload) }.value
    }
    let status = try await loadManager()?.connection.status ?? .disconnected
    if method == "core.previewDelay" && status != .disconnected && status != .invalid {
      throw NodexNativeError(code: "PREVIEW_NOT_STOPPED", message: "独立测速仅用于已断开的状态，请刷新连接状态")
    }
    if status == .connected || status == .reasserting { return try await request(method, payload) }
    guard status == .disconnected || status == .invalid else {
      throw NodexNativeError(code: "STALE_OPERATION", message: "隧道状态正在改变，请重新诊断")
    }
    #if os(iOS)
    if method == "core.subscriptionDownload", NodexSubscriptionHTTP.handles(payload) {
      return try await NodexSubscriptionHTTP.download(payload)
    }
    #endif
    var parameters = payload
    if method == "core.previewDelay", let expected = parameters["expectedInstanceId"] as? String, !expected.isEmpty {
      guard expected == lastTunnelInstanceId else {
        throw NodexNativeError(code: "STALE_OPERATION", message: "隧道状态已改变，请重新测速")
      }
      // 离线校验内核有自己的内部实例。宿主确认隧道实例后，不把该实例标识发给校验内核。
      parameters.removeValue(forKey: "expectedInstanceId")
    }
    let requestPayload = parameters
    let runtime = validator
    return try await Task.detached(priority: .userInitiated) {
      // prepare 已经完成初始化和设置同步。批次内只传节点名等短参数。
      if method != "core.previewDelay" || requestPayload["batchId"] == nil {
        try runtime.initialize(role: "validation")
        if method == "core.nodeDiagnosis" || method == "core.previewDelay" {
          try NodexSettings.restoreDesired(runtime, store: NodexSecureStore())
        }
      }
      return try runtime.invoke(method, payload: requestPayload)
    }.value
  }

  func traffic(_ method: String, _ payload: [String: Any]) async throws -> Any {
    let current = try await loadManager()
    #if os(macOS)
    if let current, scopedTunnel(current) != nil { return try await providerRequest(method, payload, on: current) }
    #endif
    if current?.connection.status == .connected || current?.connection.status == .reasserting {
      return try await request(method, payload)
    }
    let runtime = validator
    return try await withCheckedThrowingContinuation { continuation in
      management.async {
        do {
          try runtime.initialize(role: "validation")
          continuation.resume(returning: try runtime.invoke(method, payload: payload))
        } catch { continuation.resume(throwing: error) }
      }
    }
  }

  func localMitm(_ method: String, _ payload: [String: Any]) async throws -> Any {
    let runtime = validator
    let host = mitmHost
    return try await withCheckedThrowingContinuation { continuation in
      // MitM 和候选校验共用主应用的 Go 单例。只在后台队列调用，且不经 Packet Tunnel。
      management.async {
        do {
          try runtime.initialize(role: "validation")
          continuation.resume(returning: try host.invoke(method, payload, runtime: runtime))
        } catch { continuation.resume(throwing: error) }
      }
    }
  }

  func evaluateRoutingScript(_ method: String, _ payload: [String: Any]) async throws -> Any {
    let runtime = validator
    return try await withCheckedThrowingContinuation { continuation in
      // 脚本只评估候选配置，由应用进程处理，保留扩展供实际流量转发。
      management.async {
        do { continuation.resume(returning: try runtime.invoke(method, payload: payload)) }
        catch { continuation.resume(throwing: error) }
      }
    }
  }

  func request(_ method: String, _ payload: [String: Any]) async throws -> Any {
    let target = try await loadManager()
    let status = target?.connection.status ?? .disconnected
    if method == "core.mode", status == .disconnected || status == .invalid {
      // 停机预选与运行中切换的前置条件不同。旧会话发出的命令不得改写下次启动模式。
      guard !changingConnection, payload["expectedGeneration"] == nil,
        (payload["expectedRevision"] as? String ?? "").isEmpty,
        (payload["expectedInstanceId"] as? String ?? "").isEmpty, payload["group"] == nil else {
        throw NodexNativeError(code: "PROFILE_CHANGED", message: "连接状态已改变，请重新选择模式")
      }
      guard let mode = payload["mode"] as? String, ["rule", "global", "direct"].contains(mode) else {
        throw NodexNativeError(code: "INVALID_MODE", message: "出站模式无效")
      }
      #if os(macOS)
      try persistMode(mode)
      #else
      try NodexRuntime.saveInactiveTunnelMode(mode)
      #endif
      return try await snapshot()
    }
    guard let current = target, status == .connected || status == .reasserting else {
      throw NodexNativeError(code: "NOT_RUNNING", message: "请先建立系统 VPN 连接")
    }
    if method == "core.mode", payload["expectStopped"] as? Bool == true {
      throw NodexNativeError(code: "PROFILE_CHANGED", message: "系统连接已启动，请重新选择模式")
    }
    let requestGeneration = generation()
    let requestInstance = lastTunnelInstanceId
    let connectionDate = current.connection.connectedDate
    var parameters = payload
    if method == "core.select" || method == "core.mode", let expected = payload["expectedGeneration"] {
      // JS 使用宿主世代，扩展只认识自己当前的配置世代。实例、订阅和版本仍由内核核对。
      guard let expected = expected as? UInt64, expected == requestGeneration, requestInstance != nil else {
        throw NodexNativeError(code: "STALE_OPERATION", message: "隧道配置已改变，请刷新状态后重试")
      }
      parameters["expectedGeneration"] = lastGeneration
    }
    let result = try await providerRequest(method, parameters, on: current)
    if method == "core.services" {
      // 首页使用宿主世代，内核检测返回原始世代。只转换同一隧道、同一配置的回执，包括轮询中的部分结果。
      guard var checks = result as? [String: Any],
        let native = checks["generation"] as? NSNumber, native.uint64Value == lastGeneration,
        requestInstance != nil, requestInstance == lastTunnelInstanceId, requestGeneration == generation(),
        current.connection.status == .connected, current.connection.connectedDate == connectionDate else {
        throw NodexNativeError(code: "STALE_OPERATION", message: "服务检测期间连接已变化")
      }
      checks["generation"] = requestGeneration
      return checks
    }
    var response = result
    if method == "core.select" || method == "core.mode", var reply = result as? [String: Any],
      let native = reply["generation"] as? NSNumber {
      // 兼容首次读取快照前的原生命令和未带实例标识的旧扩展，不重放已接受的操作。
      if requestInstance == nil || reply["instanceId"] == nil { return try await snapshot() }
      // 精简回执与完整快照使用相同的会话校验，过期隧道的响应会被丢弃。
      guard requestInstance == (reply["instanceId"] as? String),
        requestInstance == lastTunnelInstanceId, native.uint64Value == lastGeneration,
        requestGeneration == generation(), current.connection.connectedDate == connectionDate,
        current.connection.status == .connected || current.connection.status == .reasserting else {
        throw NodexNativeError(code: "STALE_OPERATION", message: "切换期间隧道配置已改变，请刷新状态")
      }
      reply["generation"] = requestGeneration
      if reply["state"] != nil { applyHostFields(to: &reply) }
      response = reply
    }
    #if os(macOS)
    if method == "core.mode", let mode = payload["mode"] as? String, ["rule", "global", "direct"].contains(mode) {
      try? persistMode(mode)
    }
    #endif
    return response
  }

  #if os(macOS)
  private func scopedTunnel(_ target: NETunnelProviderManager?) -> String? {
    let config = (target?.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
    return try? NodexMacTunnelHandoff.identifier(config?[NodexMacTunnelHandoff.scopeKey])
  }

  private func stage(_ launch: NodexMacTunnelLaunch, on target: NETunnelProviderManager) async throws {
    // 系统扩展和宿主 UID 不同。把密文分块送进系统扩展，启动时再独立发送密钥。
    let size = launch.encrypted.count
    let chunkLimit = NodexMacTunnelHandoff.chunkLimit
    for offset in stride(from: 0, to: size, by: chunkLimit) {
      try Task.checkCancellation()
      let end = min(size, offset + chunkLimit)
      let chunk = launch.encrypted.subdata(in: offset..<end)
      let reply = try await providerRequest(NodexMacTunnelHandoff.stageMethod,
        [NodexMacTunnelHandoff.ticketKey: launch.ticket, "length": size, "offset": offset,
          "chunk": chunk.base64EncodedString()], on: target) as? [String: Any]
      guard reply?["received"] as? Int == end else {
        throw NodexNativeError(code: "VPN_HANDOFF_INVALID", message: "系统扩展没有完整接收 VPN 配置")
      }
    }
  }
  #endif

  private func providerRequest(_ method: String, _ payload: [String: Any], on target: NETunnelProviderManager) async throws -> Any {
    guard let session = target.connection as? NETunnelProviderSession else {
      throw NodexNativeError(code: "PROVIDER_SESSION", message: "系统未创建网络扩展会话")
    }
    let data = Data(try NodexJSON.encode(["method": method, "payload": payload]).utf8)
    return try await withCheckedThrowingContinuation { continuation in
      let gate = NSLock()
      var completed = false
      let finish: (Result<Any, Error>) -> Void = { result in
        gate.lock()
        guard !completed else { gate.unlock(); return }
        completed = true
        gate.unlock()
        continuation.resume(with: result)
      }
      do {
        try session.sendProviderMessage(data) { response in
          guard let response else {
            finish(.failure(NodexNativeError(code: "PROVIDER_UNAVAILABLE", message: "系统暂时无法与 VPN 隧道进程通信"))); return
          }
          guard let string = String(data: response, encoding: .utf8) else {
            finish(.failure(NodexNativeError(code: "PROVIDER_RESPONSE", message: "扩展没有返回有效响应"))); return
          }
          do { finish(.success(try NodexJSON.unwrap(string))) } catch { finish(.failure(error)) }
        }
      } catch { finish(.failure(error)) }
      // 本地 RPC 超时只影响界面查询，不触发 stopVPNTunnel。
      // 订阅下载由 Go 核心按设置限时，给隧道扩展往返额外预留 5 秒。
      let timeout: Int
      if method == "core.subscriptionDownload" {
        let value = payload["timeout"] as? Int ?? 0
        timeout = 5_000 + ((1...2_147_483_647).contains(value) ? value : 5_000)
      } else if method == "core.delay" {
        // 内核在真正开始测速时才计时，最多 30 秒。未传超时时取上限以兼容用户设置。
        let value = payload["timeout"] as? Int ?? 0
        timeout = 5_000 + (value > 0 ? min(value, 30_000) : 30_000)
      } else if method == "resources.prepareRule" || method == "resources.update" || method == NodexTunnelProfileReload.method {
        timeout = 35_000
      } else {
        timeout = method == "core.services" ? 70_000 : 20_000
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(timeout)) {
        finish(.failure(NodexNativeError(code: "PROVIDER_TIMEOUT", message: "等待扩展响应超时，现有隧道保持运行")))
      }
    }
  }
}

#if os(macOS)
private struct NodexMacTunnelLaunch {
  let ticket: String
  let encrypted: Data
  private let secret: Data
  var options: [String: NSObject] {
    [NodexMacTunnelHandoff.ticketKey: ticket as NSString, NodexMacTunnelHandoff.secretKey: secret as NSData]
  }
  var reloadOptions: [String: Any] {
    [NodexMacTunnelHandoff.ticketKey: ticket, NodexMacTunnelHandoff.secretKey: secret.base64EncodedString()]
  }

  init(scope: String, payload: [String: Any], settings: [String: Any]) throws {
    let data = Data(try NodexJSON.encode(["payload": payload, "settings": settings]).utf8)
    guard data.count <= NodexMacTunnelHandoff.sealedLimit - 28 else {
      throw NodexNativeError(code: "CONFIG_TOO_LARGE", message: "VPN 配置超过系统扩展可接收的大小")
    }
    ticket = UUID().uuidString
    let key = SymmetricKey(size: .bits256)
    let associated = Data((scope + ":" + ticket).utf8)
    guard let combined = try AES.GCM.seal(data, using: key, authenticating: associated).combined else {
      throw NodexNativeError(code: "VPN_STAGE", message: "无法加密待应用的 VPN 配置")
    }
    self.secret = key.withUnsafeBytes { Data($0) }
    self.encrypted = combined
  }
}

/// 启动请求由系统管理。提示授权后释放页面操作，保留系统请求以接收用户的授权结果。
@MainActor
private final class NodexMacSystemExtension: NSObject, OSSystemExtensionRequestDelegate {
  private var activation: OSSystemExtensionRequest?
  private var pending: CheckedContinuation<Void, Error>?

  func activate(_ identifier: String) async throws {
    guard activation == nil else { throw approvalRequired() }
    try await withCheckedThrowingContinuation { continuation in
      pending = continuation
      let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: identifier, queue: .main)
      activation = request
      request.delegate = self
      OSSystemExtensionManager.shared.submitRequest(request)
    }
  }

  private func approvalRequired() -> NodexNativeError {
    let steps: String
    if #available(macOS 15.0, *) {
      steps = "打开「系统设置 → 通用 → 登录项与扩展」，在「扩展」中点「网络扩展」右侧的 ⓘ，开启「Nodex VPN」，然后点「完成」。"
    } else {
      steps = "打开「系统设置 → 隐私与安全性」，向下找到「安全性」，点按 Nodex 系统扩展旁的「允许」。"
    }
    return NodexNativeError(code: "SYSTEM_EXTENSION_APPROVAL", message: steps + "如果系统要求验证，请使用管理员密码或触控 ID。完成后返回 Nodex，再点连接。")
  }

  private func complete(_ request: OSSystemExtensionRequest, _ result: Result<Void, Error>, finished: Bool) {
    guard request === activation else { return }
    if finished { activation = nil }
    let continuation = pending
    pending = nil
    continuation?.resume(with: result)
  }

  nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
    DispatchQueue.main.async { self.complete(request, .failure(self.approvalRequired()), finished: false) }
  }

  nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
    DispatchQueue.main.async {
      switch result {
      case .completed:
        self.complete(request, .success(()), finished: true)
      case .willCompleteAfterReboot:
        self.complete(request, .failure(NodexNativeError(code: "SYSTEM_EXTENSION_RESTART", message: "macOS 需要重新启动后才能启用 Nodex 网络扩展")), finished: true)
      @unknown default:
        self.complete(request, .failure(NodexNativeError(code: "SYSTEM_EXTENSION_UNKNOWN", message: "macOS 返回了未知的网络扩展启用状态")), finished: true)
      }
    }
  }

  nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
    DispatchQueue.main.async {
      let code = (error as NSError).code
      if (error as NSError).domain == OSSystemExtensionErrorDomain &&
        [OSSystemExtensionError.Code.authorizationRequired, .requestCanceled].contains(where: { $0.rawValue == code }) {
        self.complete(request, .failure(self.approvalRequired()), finished: true)
        return
      }
      let message = code == OSSystemExtensionError.Code.unsupportedParentBundleLocation.rawValue
        ? "请将 Nodex 移到应用程序文件夹，重新打开后再连接"
        : "macOS 未能启用 Nodex 网络扩展（错误代码 \(code)）"
      self.complete(request, .failure(NodexNativeError(code: "SYSTEM_EXTENSION_FAILED", message: message)), finished: true)
    }
  }

  nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
    withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
    .replace
  }
}
#endif

#endif

private final class AppleSubscriptionPACResult {
  var proxies: [[String: Any]]?
}

private func appleSubscriptionProxy(_ target: URL, _ timeout: TimeInterval) -> String? {
  guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
    let proxies = CFNetworkCopyProxiesForURL(target as CFURL, settings).takeRetainedValue() as? [[String: Any]],
    let first = proxies.first else { return nil }
  var selected = first
  let type = first[kCFProxyTypeKey as String] as? String
  if type == kCFProxyTypeAutoConfigurationJavaScript as String,
    let script = first[kCFProxyAutoConfigurationJavaScriptKey as String] as? String {
    guard let entries = CFNetworkCopyProxiesForAutoConfigurationScript(script as CFString, target as CFURL, nil)?
      .takeRetainedValue() as? [[String: Any]], let proxy = entries.first else { return nil }
    selected = proxy
  } else if type == kCFProxyTypeAutoConfigurationURL as String,
    let scriptURL = first[kCFProxyAutoConfigurationURLKey as String] as? URL {
    // 系统执行 PAC。结果只在当前后台 run loop 回调，退场前销毁 source。
    let result = AppleSubscriptionPACResult()
    var context = CFStreamClientContext(version: 0, info: Unmanaged.passUnretained(result).toOpaque(),
      retain: nil, release: nil, copyDescription: nil)
    let source = CFNetworkExecuteProxyAutoConfigurationURL(scriptURL as CFURL, target as CFURL, { info, entries, _ in
      let opaque: UnsafeMutableRawPointer? = info
      if let opaque { Unmanaged<AppleSubscriptionPACResult>.fromOpaque(opaque).takeUnretainedValue().proxies = entries as? [[String: Any]] }
      CFRunLoopStop(CFRunLoopGetCurrent())
    }, &context)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
    withExtendedLifetime(result) { _ = CFRunLoopRunInMode(.defaultMode, min(timeout, 10), false) }
    CFRunLoopSourceInvalidate(source)
    guard let proxy = result.proxies?.first else { return nil }
    selected = proxy
  }
  guard let selectedType = selected[kCFProxyTypeKey as String] as? String,
    let host = selected[kCFProxyHostNameKey as String] as? String, !host.isEmpty,
    let port = selected[kCFProxyPortNumberKey as String] as? Int, (1...65535).contains(port) else { return nil }
  let scheme: String
  if selectedType == (kCFProxyTypeHTTP as String) || selectedType == (kCFProxyTypeHTTPS as String) { scheme = "http" }
  else if selectedType == (kCFProxyTypeSOCKS as String) { scheme = "socks5" }
  else { return nil }
  let endpoint = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
  return "\(scheme)://\(endpoint):\(port)"
}

/// 只在主应用的串行后台队列使用。调试监听与系统 VPN 独立，iOS 仍遵循系统对应用暂停的调度。
final class NodexLocalMitm {
  private var keyInstalled = false

  func invoke(_ method: String, _ payload: [String: Any], runtime: NodexRuntime) throws -> Any {
    let enablesMitm = method == "mitm.set" && (payload["enabled"] as? Bool == true)
    let usesPrivateKey = method == "mitm.certificate" || enablesMitm
    if usesPrivateKey && !keyInstalled {
      #if os(macOS) && NODEX_STANDALONE_TUN
      let key = try NodexSecureStore.desktopMitmKey()
      #else
      guard let bundle = Bundle.main.bundleIdentifier,
        let group = Bundle.main.object(forInfoDictionaryKey: "NodexMitmKeychainGroup") as? String,
        !group.contains("$("), group.hasSuffix("." + bundle), group != NodexAppleConfiguration.keychainGroup else {
        throw NodexNativeError(code: "KEYCHAIN_NOT_CONFIGURED", message: "HTTPS 调试需要主应用私有 Keychain 权限")
      }
      let key = try NodexSecureStore.keychainSecret(in: group, service: "nodex.mitm.v1", account: "ca-wrap-key")
      #endif
      // 此操作是 Swift 和 Go 之间的内部调用，密钥不会进入 React Native。
      _ = try runtime.invoke("mitm.key.setup", payload: ["key": key.base64EncodedString()])
      keyInstalled = true
    }
    // 本机监听由本进程持有。桥接输入无权指定用于监听生命周期的外部进程。
    var parameters = payload
    parameters.removeValue(forKey: "ownerPid")
    return try runtime.invoke(method, payload: parameters)
  }
}
