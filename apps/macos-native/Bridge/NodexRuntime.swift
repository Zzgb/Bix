import Foundation

/// 宿主只做候选校验；真正的转发内核、PacketFlow 与连接位于独立扩展进程。
final class NodexRuntime {
  private let core = NodexGoCore()
  private let timeZoneQueue = DispatchQueue(label: "nodex.apple.timezone")
  private var timeZoneObserver: NSObjectProtocol?
  #if os(macOS)
  private let macTunnelInitialization = DispatchQueue(label: "nodex.apple.system-tunnel.init")
  private var macTunnelScope: String?
  #endif
  var available: Bool { core.isAvailable() }

  private static func directory(for role: String) throws -> URL {
    try NodexAppleConfiguration.container().appendingPathComponent("Core-" + role, isDirectory: true)
  }

  /// 隧道停止时，宿主从共享容器读取扩展上次确认的出站模式。
  static func savedTunnelMode() -> String {
    enum RouteMode: String, Decodable { case rule, global, direct }
    struct SavedMode: Decodable { let mode: RouteMode }

    guard let file = try? directory(for: "tunnel").appendingPathComponent("route-mode.json"),
      let data = try? Data(contentsOf: file),
      let saved = try? JSONDecoder().decode(SavedMode.self, from: data) else { return RouteMode.rule.rawValue }
    return saved.mode.rawValue
  }

  #if os(iOS)
  /// 仅由已确认停机的宿主调用。使用和扩展相同的文件及原子替换，断开时无需唤起 VPN。
  static func saveInactiveTunnelMode(_ mode: String) throws {
    let folder = try directory(for: "tunnel")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: ["mode": mode])
    try data.write(to: folder.appendingPathComponent("route-mode.json"),
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
  #endif

  func initialize(role: String) throws {
    try initialize(directory: Self.directory(for: role))
  }

  #if os(macOS)
  func initializeMacTunnel(scope: String) throws {
    try macTunnelInitialization.sync {
      if macTunnelScope == scope { return }
      guard macTunnelScope == nil else {
        throw NodexNativeError(code: "VPN_SCOPE_CHANGED", message: "当前系统 VPN 使用另一个用户的配置")
      }
      try initialize(directory: NodexMacTunnelHandoff.coreDirectory(scope))
      macTunnelScope = scope
    }
  }
  #endif

  private func initialize(directory: URL) throws {
    guard available else { throw NodexNativeError(code: "CORE_NOT_LINKED", message: "此安装包未链接 Mihomo 苹果内核，请先加入 NodexCore.xcframework") }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    #if os(macOS) && (NODEX_STANDALONE_TUN || NODEX_LOCAL_CHECK)
    // 配置加密密钥只经进程环境传给刚初始化的 Go 内核，随后立即清除；从不落盘。
    if let storageKey = try? NodexSecureStore.desktopCoreStorageKeyBase64() {
      setenv("NODEX_CORE_STORAGE_KEY", storageKey, 1)
    }
    defer { unsetenv("NODEX_CORE_STORAGE_KEY") }
    #endif
    _ = try NodexJSON.unwrap(core.initialize(directory: directory.path))
    timeZoneQueue.sync {
      if timeZoneObserver == nil {
        timeZoneObserver = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil) { [weak self] _ in
          self?.timeZoneQueue.async { [weak self] in self?.syncTrafficTimeZone() }
        }
      }
      syncTrafficTimeZone()
    }
  }

  deinit {
    if let observer = timeZoneObserver { NotificationCenter.default.removeObserver(observer) }
  }

  private func syncTrafficTimeZone() {
    let zone = TimeZone.autoupdatingCurrent
    _ = try? invoke("traffic.timezone", payload: ["name": zone.identifier, "offset": zone.secondsFromGMT()])
  }

  func invoke(_ method: String, payload: [String: Any] = [:]) throws -> Any {
    try NodexJSON.unwrap(core.invoke(method: method, payload: NodexJSON.encode(payload)))
  }

  func startPackets(_ writer: @escaping ([Data], [NSNumber]) -> Bool) throws {
    _ = try NodexJSON.unwrap(core.startPacketFlow(writer))
  }

  /// 直接利用系统已交付的批次，不等待凑满。大批次分帧提交，避免切换隧道后继续上送旧数据。
  func push(_ packets: [Data], active: () -> Bool) {
    guard !packets.isEmpty else { return }
    if packets.count == 1 {
      if active() { _ = core.pushPacket(packets[0]) }
      return
    }
    let countLimit = 32, byteLimit = 128 * 1024
    var batch = Data(capacity: min(countLimit, packets.count) * 1502)
    var count = 0
    for packet in packets {
      let length = packet.count
      guard length > 0, length <= 65535 else { continue }
      if count == countLimit || batch.count + length + 2 > byteLimit {
        guard active() else { return }
        _ = core.pushPackets(batch)
        batch.removeAll(keepingCapacity: true)
        count = 0
      }
      batch.append(UInt8(length >> 8))
      batch.append(UInt8(length & 255))
      batch.append(packet)
      count += 1
    }
    if count > 0, active() { _ = core.pushPackets(batch) }
  }

  /// 由 Go 同步归还 PacketFlow 和监听端口，仍在使用的资源在更新结束时释放。
  func stopTunnelCore() {
    do { _ = try NodexJSON.unwrap(core.stopPacketFlow()) }
    catch { NSLog("Nodex 系统隧道内核清理失败") }
  }
}
