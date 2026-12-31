import Foundation
import CryptoKit
import Security
import Darwin
#if os(macOS)

/// 宿主和隧道进程分别读取自身的常驻字节数，与系统 RSS 口径一致，无需读取其他进程或提升权限。
enum NodexProcessMemory {
  static var residentBytes: UInt64? {
    var info = mach_task_basic_info()
    let words = MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
    var count = mach_msg_type_number_t(words)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: words) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? UInt64(info.resident_size) : nil
  }
}
#endif

/// 原生错误只返回稳定代码和安全说明，不把配置、令牌和本机路径带入 JS 日志。
struct NodexNativeError: LocalizedError {
  let code: String
  let message: String
  var errorDescription: String? { message }
}

enum NodexTunnelProfileReload {
  static let method = "tunnel.reloadProfile"
  #if os(iOS)
  static let stagedKey = "nodex.tunnel.profile-reload.v1"
  #endif
}

enum NodexJSON {
  static func encode(_ value: Any) throws -> String {
    guard JSONSerialization.isValidJSONObject(value) else {
      throw NodexNativeError(code: "INVALID_JSON", message: "原生响应无法编码")
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
  }

  static func dictionary(_ source: String, maxBytes: Int = 20 * 1024 * 1024) throws -> [String: Any] {
    guard source.utf8.count <= maxBytes,
      let data = source.data(using: .utf8),
      let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw NodexNativeError(code: "INVALID_PAYLOAD", message: "请求格式无效或超过大小限制")
    }
    return value
  }

  static func success(_ value: Any) -> String {
    (try? encode(["ok": true, "data": value])) ?? failure(NodexNativeError(code: "INVALID_JSON", message: "原生响应无法编码"))
  }

  static func failure(_ error: Error) -> String {
    let known = error as? NodexNativeError
    return (try? encode(["ok": false, "error": ["code": known?.code ?? "APPLE_NATIVE_ERROR",
      "message": known?.message ?? "苹果原生操作失败，请检查权限与服务状态", "retryable": true]]))
      ?? "{\"ok\":false,\"error\":{\"code\":\"APPLE_NATIVE_ERROR\",\"message\":\"原生操作失败\"}}"
  }

  static func unwrap(_ source: String) throws -> Any {
    let reply = try dictionary(source)
    guard reply["ok"] as? Bool == true else {
      let error = reply["error"] as? [String: Any] ?? [:]
      throw NodexNativeError(code: error["code"] as? String ?? "CORE_ERROR",
        message: error["message"] as? String ?? "内核未完成操作")
    }
    return reply["data"] ?? [:]
  }

  static func required(_ value: Any?, label: String) throws -> String {
    guard let value = value as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw NodexNativeError(code: "INVALID_INPUT", message: "缺少\(label)")
    }
    return value
  }
}

enum NodexAppleConfiguration {
  static let settingsKey = "nodex.core.settings.v1"
  static let desiredMirrorKey = "nodex.core.desired-settings.v1"
  static let launchSettingsKey = "nodex.tunnel.launch-settings.v1"
  static let recoveryBlockedKey = "nodex.tunnel.recovery-blocked.v1"
  static var group: String { Bundle.main.object(forInfoDictionaryKey: "NodexAppGroup") as? String ?? "" }
  static var keychainGroup: String { Bundle.main.object(forInfoDictionaryKey: "NodexKeychainGroup") as? String ?? "" }
  static var providerIdentifier: String { Bundle.main.object(forInfoDictionaryKey: "NodexProviderBundleIdentifier") as? String ?? "" }

  #if os(macOS)
  static var isLocalCheck: Bool {
    #if NODEX_LOCAL_CHECK || NODEX_STANDALONE_TUN
    return geteuid() != 0 && Bundle.main.bundleURL.pathExtension == "app"
    #else
    return false
    #endif
  }

  #if NODEX_LOCAL_CHECK || NODEX_STANDALONE_TUN
  static func localCheckDirectory(_ child: String? = nil, create: Bool = true) throws -> URL {
    let files = FileManager.default
    let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    let base = support.appendingPathComponent("Nodex Local Check", isDirectory: true)
    try validateLocalDirectory(base, create: true)
    guard let child else { return base }
    let directory = base.appendingPathComponent(child, isDirectory: true)
    try validateLocalDirectory(directory, create: create)
    return directory
  }

  private static func validateLocalDirectory(_ directory: URL, create: Bool) throws {
    var info = stat()
    if lstat(directory.path, &info) != 0, errno == ENOENT {
      guard create else { return }
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    }
    guard lstat(directory.path, &info) == 0, info.st_uid == geteuid(),
      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_mode & 0o777 == 0o700 else {
      throw NodexNativeError(code: "LOCAL_CHECK_STORAGE", message: "无法访问本机的私有配置目录，已保留原文件")
    }
  }
  #endif
  #endif

  static func container() throws -> URL {
    #if os(macOS)
    #if NODEX_LOCAL_CHECK || NODEX_STANDALONE_TUN
    if isLocalCheck { return try localCheckDirectory() }
    #endif
    let validGroup = group.hasPrefix("group.") || group.range(of: #"^[A-Z0-9]{10}\.[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil
    #else
    let validGroup = group.hasPrefix("group.")
    #endif
    guard validGroup, !group.contains("$("),
      let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
      throw NodexNativeError(code: "APP_GROUP_NOT_CONFIGURED", message: "App Group 未配置或签名不匹配，请检查苹果工程的共享容器权限")
    }
    return url
  }
}

#if os(macOS)
/// 图形宿主和系统扩展属于不同用户。系统端只在自己的沙盒容器中保存交接密文和运行数据。
enum NodexMacTunnelHandoff {
  static let scopeKey = "nodexScope"
  static let ticketKey = "ticket"
  static let secretKey = "secret"
  static let stageMethod = "tunnel.stage"
  static let modeMethod = "tunnel.mode"
  // 预留 Base64 膨胀与 JSON 字段空间，避免把整份大型订阅塞进一条系统 IPC。
  static let chunkLimit = 32 * 1024
  static let sealedLimit = 20 * 1024 * 1024 + 28
  static let lifetime: TimeInterval = 180
  private static let stageName = "PendingTunnel"
  private static let sizeHeaderBytes = 8

  static func identifier(_ value: Any?) throws -> String {
    guard let text = value as? String, let id = UUID(uuidString: text), id.uuidString == text else {
      throw NodexNativeError(code: "VPN_HANDOFF_INVALID", message: "VPN 配置标识无效，请在 Nodex 内重新连接")
    }
    return text
  }

  static func privateDirectory(_ scope: String) throws -> URL {
    guard geteuid() == 0 else { throw storageError() }
    let container = try NodexAppleConfiguration.container()
    var group = stat()
    // 容器解析必须获得系统扩展自己的根目录，拒绝落在登录用户可改写的路径。
    guard lstat(container.path, &group) == 0, group.st_uid == 0,
      group.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), group.st_mode & 0o022 == 0 else { throw storageError() }
    let namespace = container.appendingPathComponent("SystemTunnel", isDirectory: true)
    try ensurePrivateDirectory(namespace)
    let directory = namespace.appendingPathComponent(try identifier(scope), isDirectory: true)
    try ensurePrivateDirectory(directory)
    return directory
  }

  static func coreDirectory(_ scope: String) throws -> URL {
    let directory = try privateDirectory(scope).appendingPathComponent("Core-tunnel", isDirectory: true)
    try ensurePrivateDirectory(directory)
    return directory
  }

  private static func ensurePrivateDirectory(_ directory: URL) throws {
    var info = stat()
    if lstat(directory.path, &info) != 0, errno == ENOENT {
      // 统计查询和启动交接可并行创建同一目录；最终只接受所有者、类型和权限均正确的路径。
      try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    }
    guard lstat(directory.path, &info) == 0, info.st_uid == 0,
      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_mode & 0o777 == 0o700 else { throw storageError() }
  }

  private static func storageError() -> NodexNativeError {
    NodexNativeError(code: "VPN_HANDOFF_STORAGE", message: "系统扩展无法访问自己的私有配置目录")
  }

  private static func stageDirectory(_ scope: String) throws -> URL {
    let directory = try privateDirectory(scope).appendingPathComponent(stageName, isDirectory: true)
    try ensurePrivateDirectory(directory)
    return directory
  }

  private static func stageFile(_ directory: URL, ticket: String) -> URL {
    directory.appendingPathComponent(ticket + ".sealed")
  }

  static func stage(_ scope: String, payload: [String: Any]) throws -> (ticket: String, received: Int, firstChunk: Bool) {
    let ticket = try identifier(payload[ticketKey])
    guard let offset = payload["offset"] as? Int, let length = payload["length"] as? Int,
      (29...sealedLimit).contains(length), offset >= 0, offset < length,
      let encoded = payload["chunk"] as? String, encoded.utf8.count <= 4 * ((chunkLimit + 2) / 3),
      let chunk = Data(base64Encoded: encoded), !chunk.isEmpty,
      chunk.count <= min(chunkLimit, length - offset) else {
      throw NodexNativeError(code: "VPN_HANDOFF_INVALID", message: "VPN 配置分块格式或大小无效")
    }
    let directory = try stageDirectory(scope)
    let file = stageFile(directory, ticket: ticket)
    if offset == 0 {
      // 每个用户配置只允许一个待启动候选。接收密文时不影响现有 VPN 连接。
      let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      for old in files where old.pathExtension == "sealed" { try FileManager.default.removeItem(at: old) }
      var initial = Data(String(format: "%08d", length).utf8)
      initial.append(chunk)
      try initial.write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    } else {
      try requireFresh(file)
      let output = try FileHandle(forUpdating: file)
      defer { try? output.close() }
      let header = try output.read(upToCount: sizeHeaderBytes)
      guard header == Data(String(format: "%08d", length).utf8),
        try output.seekToEnd() == UInt64(sizeHeaderBytes + offset) else {
        throw NodexNativeError(code: "VPN_HANDOFF_INVALID", message: "VPN 配置分块顺序无效，请在 Nodex 内重试")
      }
      try output.write(contentsOf: chunk)
    }
    return (ticket, offset + chunk.count, offset == 0)
  }

  static func expire(_ scope: String, ticket: String) {
    guard let directory = try? stageDirectory(scope) else { return }
    try? FileManager.default.removeItem(at: stageFile(directory, ticket: ticket))
  }

  private static func requireFresh(_ file: URL) throws {
    guard let values = try? file.resourceValues(forKeys: [.creationDateKey, .fileSizeKey]),
      let created = values.creationDate, abs(created.timeIntervalSinceNow) <= lifetime,
      let bytes = values.fileSize, ((sizeHeaderBytes + 1)...(sizeHeaderBytes + sealedLimit)).contains(bytes) else {
      throw NodexNativeError(code: "VPN_HANDOFF_EXPIRED", message: "VPN 配置交接已失效，请在 Nodex 内重新连接")
    }
  }

  static func take(_ scope: String, options: [String: NSObject]?) throws -> (payload: [String: Any], settings: [String: Any]) {
    guard let ticketValue = options?[ticketKey], let secret = options?[secretKey] as? Data, secret.count == 32 else {
      throw NodexNativeError(code: "VPN_HANDOFF_REQUIRED", message: "请在 Nodex 内连接 VPN，由应用提交加密配置")
    }
    let ticket = try identifier(ticketValue)
    let file = stageFile(try stageDirectory(scope), ticket: ticket)
    defer { try? FileManager.default.removeItem(at: file) }
    try requireFresh(file)
    let saved = try Data(contentsOf: file)
    let sealed = saved.dropFirst(sizeHeaderBytes)
    guard Int(String(decoding: saved.prefix(sizeHeaderBytes), as: UTF8.self)) == sealed.count else {
      throw NodexNativeError(code: "VPN_HANDOFF_INVALID", message: "VPN 配置交接未完整接收，请在 Nodex 内重新连接")
    }
    let clear: Data
    do {
      let box = try AES.GCM.SealedBox(combined: sealed)
      let binding = Data((scope + ":" + ticket).utf8)
      clear = try AES.GCM.open(box, using: SymmetricKey(data: secret), authenticating: binding)
    } catch {
      throw NodexNativeError(code: "VPN_HANDOFF_INVALID", message: "VPN 配置身份校验失败，请在 Nodex 内重新连接")
    }
    guard let source = String(data: clear, encoding: .utf8) else {
      throw NodexNativeError(code: "VPN_HANDOFF_INVALID", message: "VPN 配置交接格式无效")
    }
    let envelope = try NodexJSON.dictionary(source)
    guard let payload = envelope["payload"] as? [String: Any], let settings = envelope["settings"] as? [String: Any] else {
      throw NodexNativeError(code: "VPN_HANDOFF_INVALID", message: "VPN 配置交接缺少候选或启动设置")
    }
    return (payload, settings)
  }
}
#endif

/// 响应中的只读状态不可回写核心；共享的已保存偏好与上次确认连接偏好分别存放。
enum NodexSettings {
  private static let preferenceKeys = ["testUrl", "testTimeout", "logLevel", "ipv6", "tcpConcurrent", "unifiedDelay", "findProcessMode", "dns", "overrides", "ports", "portsConfigured", "subscriptionUserAgent"]

  /// 完整投影不做默认值合并；只读运行状态不能写入待应用设置。
  static func syncPayload(_ view: [String: Any]) throws -> [String: Any] {
    var settings: [String: Any] = [:]
    for key in preferenceKeys {
      guard let value = view[key] else { throw NodexNativeError(code: "SETTINGS_RESPONSE", message: "未取得完整的待应用设置") }
      settings[key] = value
    }
    return ["settings": settings]
  }

  static func desired(_ store: NodexSecureStore) throws -> [String: Any]? {
    guard let value = try store.read(NodexAppleConfiguration.desiredMirrorKey) else { return nil }
    guard let payload = value as? [String: Any], payload["settings"] is [String: Any] else {
      throw NodexNativeError(code: "SETTINGS_MIRROR_INVALID", message: "待应用设置记录格式无效")
    }
    return payload
  }

  /// 优先读取完整设置快照，未迁移时回放已保存的增量设置。
  static func restoreDesired(_ runtime: NodexRuntime, store: NodexSecureStore) throws {
    if let payload = try desired(store) { _ = try runtime.invoke("settings.sync", payload: payload) }
    else if let saved = try store.read(NodexAppleConfiguration.settingsKey) as? [String: Any] {
      _ = try runtime.invoke("settings.set", payload: ["patch": saved])
    }
  }

  /// 迁移只读取本机旧记录，不调用核心或 VPN；坏记录不能被解释为“没有设置”。
  static func legacy(_ store: NodexSecureStore) throws -> [String: Any] {
    let saved: [String: Any]?
    if let secure = try store.readSmallObject(NodexAppleConfiguration.settingsKey, maxBytes: 256 * 1024) { saved = secure }
    else {
      let file = try NodexAppleConfiguration.container().appendingPathComponent("Core-validation/core-settings.json")
      saved = try readLegacyFile(file, maxBytes: 256 * 1024)
    }
    guard let saved else { return ["present": false] }
    var settings: [String: Any]
    if let patch = saved["patch"] { guard let value = patch as? [String: Any] else { throw NodexNativeError(code: "SETTINGS_LEGACY_INVALID", message: "旧设置记录格式无效") }; settings = value }
    else { settings = saved }
    let view = saved["view"] as? [String: Any] ?? saved
    settings["_portsConfigured"] = (view["portsConfigured"] as? Bool) ?? (settings["_portsConfigured"] as? Bool) ?? (settings["ports"] != nil)
    return ["present": true, "settings": settings]
  }

  private static func readLegacyFile(_ url: URL, maxBytes: Int) throws -> [String: Any]? {
    let handle: FileHandle
    do { handle = try FileHandle(forReadingFrom: url) }
    catch {
      let value = error as NSError
      if value.domain == NSCocoaErrorDomain && [CocoaError.Code.fileNoSuchFile.rawValue, CocoaError.Code.fileReadNoSuchFile.rawValue].contains(value.code) { return nil }
      throw NodexNativeError(code: "SETTINGS_LEGACY_READ_FAILED", message: "无法读取旧设置文件，请检查权限")
    }
    defer { try? handle.close() }
    let data: Data
    do { data = try readBounded(handle, maxBytes: maxBytes) }
    catch { throw NodexNativeError(code: "SETTINGS_LEGACY_READ_FAILED", message: "无法读取旧设置文件") }
    return try legacyObject(data, maxBytes: maxBytes)
  }

  static func legacyObject(_ data: Data, maxBytes: Int) throws -> [String: Any] {
    guard data.count <= maxBytes else { throw NodexNativeError(code: "SETTINGS_LEGACY_TOO_LARGE", message: "旧设置记录超过 256 KiB") }
    guard String(data: data, encoding: .utf8) != nil else { throw NodexNativeError(code: "SETTINGS_LEGACY_ENCODING", message: "旧设置记录不是有效 UTF-8") }
    guard let value = try? JSONSerialization.jsonObject(with: data), let object = value as? [String: Any] else {
      throw NodexNativeError(code: "SETTINGS_LEGACY_INVALID", message: "旧设置记录不是有效 JSON 对象")
    }
    return object
  }

  /// FileHandle 允许短读；循环至 EOF 或上限加一，不能把前半份文件误认成完整记录。
  static func readBounded(_ handle: FileHandle, maxBytes: Int) throws -> Data {
    var result = Data()
    while result.count <= maxBytes {
      let part = try handle.read(upToCount: min(16 * 1024, maxBytes + 1 - result.count)) ?? Data()
      if part.isEmpty { break }
      result.append(part)
    }
    return result
  }

  static func patch(_ view: [String: Any]) -> [String: Any] {
    var result: [String: Any] = [:]
    for key in ["testUrl", "testTimeout", "logLevel", "ipv6", "tcpConcurrent", "unifiedDelay", "findProcessMode", "dns", "ports", "subscriptionUserAgent", "overrides"] {
      // 用户未指定端口时由内核自动避让端口冲突。
      // 手动指定时仅传入 ports，portsConfigured 是只读状态。
      if key == "ports", view["portsConfigured"] as? Bool == false { continue }
      if let value = view[key] { result[key] = value }
    }
    return result
  }
}

/// 配置使用私有 JSON 文件。只有兼容旧密文时访问状态密钥；调试证书私钥仍独立保管。
/// 不用 UserDefaults 保存令牌，也不在 NetworkExtension 的 providerConfiguration 中放订阅内容。
final class NodexSecureStore {
  private static let maxPlainBytes = 20 * 1024 * 1024
  private static let encryptionOverhead = 28
  private static let recoverableKeys: Set<String> = ["nodex.client.v1", "nodex.settings.v1"]

  private func encryptionKey(createIfMissing: Bool = true) throws -> SymmetricKey {
    #if os(macOS)
    #if NODEX_LOCAL_CHECK || NODEX_STANDALONE_TUN
    if NodexAppleConfiguration.isLocalCheck {
      return SymmetricKey(data: try Self.localCheckSecret(createIfMissing: createIfMissing))
    }
    #endif
    #endif
    let accessGroup = NodexAppleConfiguration.keychainGroup
    guard !accessGroup.isEmpty, !accessGroup.contains("$(") else {
      throw NodexNativeError(code: "KEYCHAIN_NOT_CONFIGURED", message: "共享 Keychain 权限尚未配置")
    }
    return SymmetricKey(data: try Self.keychainSecret(in: accessGroup, service: "nodex.encryption.v1",
      account: "state-key", createIfMissing: createIfMissing))
  }

  private static func keyQuery(in accessGroup: String, service: String, account: String) -> [String: Any] {
    var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service, kSecAttrAccount as String: account,
      kSecAttrAccessGroup as String: accessGroup]
    #if os(macOS)
    query[kSecUseDataProtectionKeychain as String] = true
    #endif
    return query
  }

  private static func existingSecret(_ query: [String: Any]) throws -> Data? {
    var read = query
    read[kSecReturnData as String] = true
    read[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(read as CFDictionary, &result)
    if status == errSecSuccess, let data = result as? Data, data.count == 32 { return data }
    guard status == errSecItemNotFound else {
      throw NodexNativeError(code: "KEYCHAIN_UNAVAILABLE", message: "无法读取安全存储，请解锁设备并检查签名权限")
    }
    return nil
  }

  static func keychainSecret(in accessGroup: String, service: String, account: String,
    createIfMissing: Bool = true) throws -> Data {
    let query = keyQuery(in: accessGroup, service: service, account: account)
    if let data = try existingSecret(query) { return data }
    guard createIfMissing else { throw NodexNativeError(code: "KEYCHAIN_UNAVAILABLE", message: "没有找到旧设置对应的安全存储密钥") }
    var bytes = Data(count: 32)
    let randomStatus = bytes.withUnsafeMutableBytes { pointer in
      SecRandomCopyBytes(kSecRandomDefault, 32, pointer.baseAddress!)
    }
    guard randomStatus == errSecSuccess else { throw NodexNativeError(code: "KEYCHAIN_ERROR", message: "无法创建安全存储密钥") }
    var add = query
    add[kSecValueData as String] = bytes
    add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let addStatus = SecItemAdd(add as CFDictionary, nil)
    if addStatus == errSecDuplicateItem {
      return try keychainSecret(in: accessGroup, service: service, account: account, createIfMissing: false)
    }
    guard addStatus == errSecSuccess else { throw NodexNativeError(code: "KEYCHAIN_ERROR", message: "无法保存安全存储密钥，请检查共享 Keychain 权限") }
    return bytes
  }

  #if os(macOS)
  #if NODEX_LOCAL_CHECK || NODEX_STANDALONE_TUN
  #if NODEX_STANDALONE_TUN
  // 独立版无需共享访问组。调试 CA 使用单独的派生密钥，状态密钥不交给内核或授权助手。
  static func desktopMitmKey() throws -> Data {
    let key = SymmetricKey(data: try localCheckSecret(createIfMissing: true))
    let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key,
      info: Data("nodex.macos.mitm.ca-wrap.v1".utf8), outputByteCount: 32)
    return derived.withUnsafeBytes { Data($0) }
  }
  #endif
  private static let localCheckKeyLock = NSLock()
  private static var localCheckKey: Data?

  private static var localStateKeyFileURL: URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Bix Local State", isDirectory: true)
      .appendingPathComponent("state-key", isDirectory: false)
  }

  /// 读取权限 0600 的本机状态密钥文件；存在即使用，不访问钥匙串，避免每次启动弹授权。
  private static func readLocalStateKeyFile() -> Data? {
    guard let url = localStateKeyFileURL, let data = try? Data(contentsOf: url), data.count == 32 else { return nil }
    return data
  }

  private static func writeLocalStateKeyFile(_ bytes: Data) -> Bool {
    guard let url = localStateKeyFileURL else { return false }
    let directory = url.deletingLastPathComponent()
    let fileManager = FileManager.default
    do {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
      let temp = directory.appendingPathComponent(".state-key-\(UUID().uuidString)")
      try bytes.write(to: temp, options: [.withoutOverwriting])
      try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
      guard rename(temp.path, url.path) == 0 else { try? fileManager.removeItem(at: temp); return false }
      return true
    } catch { return false }
  }

  private static func localCheckSecret(createIfMissing: Bool) throws -> Data {
    localCheckKeyLock.lock()
    defer { localCheckKeyLock.unlock() }
    if let localCheckKey { return localCheckKey }
    if let fileKey = readLocalStateKeyFile() {
      localCheckKey = fileKey
      return fileKey
    }
    var loginKeychain: SecKeychain?
    guard SecKeychainCopyDefault(&loginKeychain) == errSecSuccess, let loginKeychain else {
      throw NodexNativeError(code: "KEYCHAIN_UNAVAILABLE", message: "无法访问当前用户的登录钥匙串，已保留原配置")
    }
    // 旧版密钥可能在登录钥匙串；首次读取成功后迁移到 0600 密钥文件，此后不再访问钥匙串。
    let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "io.github.zzgb.bix.encryption.v1", kSecAttrAccount as String: "state-key"]
    var read = query
    read[kSecMatchSearchList as String] = [loginKeychain]
    read[kSecReturnData as String] = true
    read[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(read as CFDictionary, &result)
    if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
      _ = writeLocalStateKeyFile(bytes)
      localCheckKey = bytes
      return bytes
    }
    guard status == errSecItemNotFound else {
      throw NodexNativeError(code: "KEYCHAIN_UNAVAILABLE", message: "无法读取本机的安全存储，请检查登录钥匙串权限")
    }
    guard createIfMissing, try hasNoLocalCheckRecords() else {
      throw NodexNativeError(code: "KEYCHAIN_UNAVAILABLE", message: "找不到本地配置对应的钥匙串密钥，已保留原文件")
    }
    var bytes = Data(count: 32)
    let randomStatus = bytes.withUnsafeMutableBytes { buffer in
      SecRandomCopyBytes(kSecRandomDefault, 32, buffer.baseAddress!)
    }
    guard randomStatus == errSecSuccess, writeLocalStateKeyFile(bytes) else {
      throw NodexNativeError(code: "KEYCHAIN_ERROR", message: "无法创建本机安全存储密钥文件")
    }
    localCheckKey = bytes
    return bytes
  }

  /// 给 Go 内核的配置加密密钥（HKDF 域分离）；只经环境变量传入内存，不写入磁盘。
  static func desktopCoreStorageKeyBase64() throws -> String {
    let key = SymmetricKey(data: try localCheckSecret(createIfMissing: true))
    let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key,
      info: Data("io.github.zzgb.bix.core-storage.v1".utf8), outputByteCount: 32)
    return derived.withUnsafeBytes { Data($0) }.base64EncodedString()
  }

  private static func hasNoLocalCheckRecords() throws -> Bool {
    for name in ["EncryptedState", "ConfigurationBackups"] {
      let directory = try NodexAppleConfiguration.localCheckDirectory(name, create: false)
      if FileManager.default.fileExists(atPath: directory.path) {
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        if files.contains(where: { $0.hasSuffix(".bin") }) { return false }
      }
    }
    return true
  }
  #endif
  #endif

  private func recordDirectory(_ name: String, create: Bool) throws -> URL {
    #if os(macOS)
    #if NODEX_LOCAL_CHECK || NODEX_STANDALONE_TUN
    if NodexAppleConfiguration.isLocalCheck { return try NodexAppleConfiguration.localCheckDirectory(name, create: create) }
    #endif
    #endif
    let directory = try NodexAppleConfiguration.container().appendingPathComponent(name, isDirectory: true)
    if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    return directory
  }

  private func file(_ key: String, createDirectory: Bool = true) throws -> URL {
    let directory = try recordDirectory("EncryptedState", create: createDirectory)
    let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    let current = directory.appendingPathComponent(digest + ".bin")
    if createDirectory || FileManager.default.fileExists(atPath: current.path) { return current }
    return directory.appendingPathComponent(digest + ".json")
  }

  /// 读取签名访问组内的密钥，Mac 独立版使用专用登录钥匙串。
  private func existingStateKey(in group: String) throws -> SymmetricKey? {
    #if os(macOS) && (NODEX_LOCAL_CHECK || NODEX_STANDALONE_TUN)
    if NodexAppleConfiguration.isLocalCheck {
      guard group == NodexAppleConfiguration.keychainGroup else { return nil }
      return try encryptionKey(createIfMissing: false)
    }
    #endif
    let query = Self.keyQuery(in: group, service: "nodex.encryption.v1", account: "state-key")
    return try Self.existingSecret(query).map { SymmetricKey(data: $0) }
  }

  /// 迁移旧密文时只访问签名关联的 App Group。
  /// 密文通过 GCM 验证后才可读取，读取期间不创建密钥或改写原文件。
  private func legacyStateKey() throws -> SymmetricKey? {
    let group = NodexAppleConfiguration.group
    guard group.hasPrefix("group."), NodexAppleConfiguration.keychainGroup.hasSuffix("." + group) else { return nil }
    return try existingStateKey(in: group)
  }

  private func openRecord(_ encrypted: Data) throws -> Data {
    guard let sealed = try? AES.GCM.SealedBox(combined: encrypted) else { throw corruptState() }
    let current = try existingStateKey(in: NodexAppleConfiguration.keychainGroup)
    if let current, let clear = try? AES.GCM.open(sealed, using: current) { return clear }
    let legacy = try legacyStateKey()
    if let legacy, let clear = try? AES.GCM.open(sealed, using: legacy) { return clear }
    if current == nil && legacy == nil {
      throw NodexNativeError(code: "KEYCHAIN_UNAVAILABLE", message: "没有找到旧设置对应的安全存储密钥")
    }
    throw NodexNativeError(code: "STORAGE_DECRYPT_FAILED", message: "本地状态未通过完整性校验，已保留原文件")
  }

  // 主应用与 VPN 扩展可能同时访问同一个 App Group。在判定旧格式之前加锁，
  // 防止慢速解密结束时把另一进程刚保存的新设置覆盖掉。
  private func withStateLock<T>(_ operation: () throws -> T) throws -> T {
    let directory = try recordDirectory("EncryptedState", create: true)
    let fd = Darwin.open(directory.appendingPathComponent(".migration.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw NodexNativeError(code: "STORAGE_READ_FAILED", message: "无法访问本地配置目录") }
    defer { Darwin.close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw NodexNativeError(code: "STORAGE_READ_FAILED", message: "本地配置暂时不可用") }
    return try operation()
  }

  func read(_ key: String, recoveryDefault: Any? = nil) throws -> Any? {
    try withStateLock { try readLocked(key, recoveryDefault: recoveryDefault) }
  }

  private func readLocked(_ key: String, recoveryDefault: Any?) throws -> Any? {
    let url = try file(key, createDirectory: false)
    let handle: FileHandle
    do { handle = try FileHandle(forReadingFrom: url) }
    catch {
      let failure = error as NSError
      if failure.domain == NSCocoaErrorDomain && [CocoaError.Code.fileNoSuchFile.rawValue, CocoaError.Code.fileReadNoSuchFile.rawValue].contains(failure.code) { return nil }
      throw NodexNativeError(code: "STORAGE_READ_FAILED", message: "暂时无法读取本地状态，已保留原文件")
    }
    defer { try? handle.close() }
    let maxBytes = Self.maxPlainBytes + Self.encryptionOverhead
    let encrypted: Data
    do { encrypted = try NodexSettings.readBounded(handle, maxBytes: maxBytes) }
    catch { throw NodexNativeError(code: "STORAGE_READ_FAILED", message: "暂时无法读取本地状态，已保留原文件") }
    guard encrypted.count <= maxBytes else {
      throw NodexNativeError(code: "STORAGE_TOO_LARGE", message: "本地状态文件超过安全存储限制")
    }
    let clear = url.pathExtension == "bin" ? try openRecord(encrypted) : encrypted
    guard clear.count <= Self.maxPlainBytes else { throw NodexNativeError(code: "STORAGE_TOO_LARGE", message: "本地状态文件过大") }
    let value: Any
    do { value = try JSONSerialization.jsonObject(with: clear, options: [.fragmentsAllowed]) }
    catch { throw corruptState() }
    if let defaults = recoveryDefault as? NSDictionary, let live = value as? NSDictionary,
      Self.recoverableKeys.contains(key), live.isEqual(defaults),
      let restored = try restoreLegacyBackup(key, defaults: defaults, destination: url) { return restored }
    if url.pathExtension != "bin" { try commit(clear, to: url) }
    return value
  }

  /// 仅当主记录仍为恢复默认值时，才尝试还原经过验证的密文备份。
  /// 迁移标记防止用户主动清空订阅后再次导入旧数据。
  private func restoreLegacyBackup(_ key: String, defaults: NSDictionary, destination: URL) throws -> Any? {
    let files = FileManager.default
    let directory = try recordDirectory("ConfigurationBackups", create: false)
    let marker = directory.appendingPathComponent("keychain-migrated-" + key)
    guard files.fileExists(atPath: directory.path), !files.fileExists(atPath: marker.path) else { return nil }
    let candidates = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
      .filter { $0.lastPathComponent.hasPrefix(key + "-") && $0.pathExtension == "bin" }
      .map { (file: $0, date: try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) }
      .sorted { $0.date > $1.date }
    guard !candidates.isEmpty, let legacy = try legacyStateKey() else { return nil }
    for candidate in candidates {
      let handle = try FileHandle(forReadingFrom: candidate.file)
      defer { try? handle.close() }
      let data = try NodexSettings.readBounded(handle, maxBytes: Self.maxPlainBytes + Self.encryptionOverhead)
      guard data.count <= Self.maxPlainBytes + Self.encryptionOverhead,
        let box = try? AES.GCM.SealedBox(combined: data), let clear = try? AES.GCM.open(box, using: legacy),
        let old = try? JSONSerialization.jsonObject(with: clear) as? NSDictionary,
        old["version"] as? Int == 1, !old.isEqual(defaults) else { continue }
      if key == "nodex.client.v1", (old["profiles"] as? [Any])?.isEmpty != false { continue }
      if key == "nodex.settings.v1", !(old["preferences"] is NSDictionary) { continue }
      try commit(clear, to: destination)
      try Data().write(to: marker, options: .atomic)
      NSLog("Nodex 已从旧钥匙串验证并还原本地备份（%@）", key)
      return old
    }
    return nil
  }

  private func corruptState() -> NodexNativeError {
    NodexNativeError(code: "STORAGE_CORRUPT", message: "本地状态格式损坏，已保留原文件")
  }

  /// 仅迁移未超出读取上限且通过完整性和 JSON 校验的旧设置。
  func readSmallObject(_ key: String, maxBytes: Int) throws -> [String: Any]? {
    try withStateLock { try smallObjectLocked(key, maxBytes: maxBytes) }
  }

  private func smallObjectLocked(_ key: String, maxBytes: Int) throws -> [String: Any]? {
    let url = try file(key, createDirectory: false)
    let handle: FileHandle
    do { handle = try FileHandle(forReadingFrom: url) }
    catch {
      let value = error as NSError
      if value.domain == NSCocoaErrorDomain && [CocoaError.Code.fileNoSuchFile.rawValue, CocoaError.Code.fileReadNoSuchFile.rawValue].contains(value.code) { return nil }
      throw NodexNativeError(code: "SETTINGS_LEGACY_READ_FAILED", message: "无法读取旧设置安全记录，请检查权限")
    }
    defer { try? handle.close() }
    do {
      // AES-GCM combined 的 nonce/tag 共 28 字节，多读一字节检测超限。
      let encrypted = try NodexSettings.readBounded(handle, maxBytes: maxBytes + 28)
      guard encrypted.count <= maxBytes + 28 else { throw NodexNativeError(code: "SETTINGS_LEGACY_TOO_LARGE", message: "旧设置记录超过 256 KiB") }
      let clear = url.pathExtension == "bin" ? try openRecord(encrypted) : encrypted
      let object = try NodexSettings.legacyObject(clear, maxBytes: maxBytes)
      if url.pathExtension != "bin" { try commit(clear, to: url) }
      return object
    } catch let error as NodexNativeError { throw error }
    catch { throw NodexNativeError(code: "SETTINGS_LEGACY_READ_FAILED", message: "旧设置安全记录无法读取或已损坏") }
  }

  func write(_ key: String, value: Any) throws {
    let clear = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    try withStateLock { try commit(clear, to: file(key)) }
  }

  // 所有配置状态都先 AES-256-GCM 加密，再与目标同目录暂存、校验并原子替换为 .bin；旧明文 .json 仅在迁移时读取，写成功即删除。
  private func commit(_ clear: Data, to file: URL) throws {
    guard clear.count <= Self.maxPlainBytes else { throw NodexNativeError(code: "STORAGE_LIMIT", message: "保存内容超过本机存储限制") }
    let sealed: Data
    do {
      let key = try encryptionKey(createIfMissing: true)
      guard let combined = try AES.GCM.seal(clear, using: key).combined else {
        throw NodexNativeError(code: "STORAGE_ENCRYPT_FAILED", message: "无法加密本地配置")
      }
      sealed = combined
    } catch let error as NodexNativeError {
      throw error
    } catch {
      throw NodexNativeError(code: "STORAGE_ENCRYPT_FAILED", message: "无法加密本地配置，已保留原文件")
    }
    let base = file.deletingPathExtension()
    let target = base.appendingPathExtension("bin")
    let legacy = base.appendingPathExtension("json")
    let temp = target.deletingLastPathComponent().appendingPathComponent(".new-" + UUID().uuidString)
    let files = FileManager.default
    defer { try? files.removeItem(at: temp) }
    try sealed.write(to: temp, options: [.withoutOverwriting])
    try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
    guard try Data(contentsOf: temp) == sealed, rename(temp.path, target.path) == 0 else {
      throw NodexNativeError(code: "STORAGE_WRITE_FAILED", message: "无法保存加密配置，已保留原文件")
    }
    if files.fileExists(atPath: legacy.path) { try? files.removeItem(at: legacy) }
  }

  /// 启动时把既有明文状态全部迁移为密文并移除明文文件；损坏的明文文件保持原样，避免误删。
  func migrateLegacyPlaintextRecords() {
    try? withStateLock {
      let directory = try recordDirectory("EncryptedState", create: true)
      let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
      for url in files where url.pathExtension == "json" {
        guard let data = try? Data(contentsOf: url), data.count <= Self.maxPlainBytes,
          (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil else { continue }
        try? commit(data, to: url)
      }
    }
  }

  /// 仅恢复明确允许的记录，原始文件按原格式备份。
  func recover(_ key: String, value: Any) throws -> String {
    try withStateLock { try recoverLocked(key, value: value) }
  }

  private func recoverLocked(_ key: String, value: Any) throws -> String {
    guard Self.recoverableKeys.contains(key) else {
      throw NodexNativeError(code: "INVALID_STORAGE_KEY", message: "此本地记录不支持配置恢复")
    }
    let source = try file(key, createDirectory: false)
    let clear = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
    let backup: URL
    do {
      let backups = try recordDirectory("ConfigurationBackups", create: true)
      backup = backups.appendingPathComponent("\(key)-\(UUID().uuidString).\(source.pathExtension)")
      try FileManager.default.copyItem(at: source, to: backup)
    } catch {
      throw NodexNativeError(code: "STORAGE_BACKUP_FAILED", message: "无法备份旧配置，已保留原文件")
    }
    try commit(clear, to: source)
    return backup.path
  }

  func remove(_ key: String) throws {
    try withStateLock {
      let target = try file(key)
      for url in [target.deletingPathExtension().appendingPathExtension("bin"), target] {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
      }
    }
  }
}
