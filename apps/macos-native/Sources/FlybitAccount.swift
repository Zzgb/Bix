import AppKit
import Combine
import Foundation
import Security
import SwiftUI
import UniformTypeIdentifiers

enum ImportMode: String, CaseIterable, Identifiable {
  case link
  case flybit
  case file

  var id: String { rawValue }
  var title: String {
    switch self {
    case .link: return "订阅链接"
    case .flybit: return "Flybit 账号登录"
    case .file: return "本地文件"
    }
  }
}

struct FlybitAccountError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// Flybit 登录凭据的钥匙串存取（登录钥匙串的通用密码项，服务名按站点区分）。
enum FlybitKeychain {
  static func service(for baseUrl: String) -> String {
    "io.github.zzgb.bix.flybit." + (URL(string: baseUrl)?.host ?? baseUrl)
  }

  static func save(baseUrl: String, identifier: String, password: String) {
    guard !identifier.isEmpty, !password.isEmpty else { return }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service(for: baseUrl),
      kSecAttrAccount as String: identifier,
    ]
    let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data(password.utf8)] as CFDictionary)
    if update == errSecItemNotFound {
      var add = query
      add[kSecValueData as String] = Data(password.utf8)
      SecItemAdd(add as CFDictionary, nil)
    }
  }

  static func load(baseUrl: String) -> [(identifier: String, password: String)] {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service(for: baseUrl),
      kSecReturnAttributes as String: true,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
    return items.compactMap { item in
      guard let account = item[kSecAttrAccount as String] as? String,
            let data = item[kSecValueData as String] as? Data,
            let password = String(data: data, encoding: .utf8) else { return nil }
      return (account, password)
    }
  }
}

/// 原生账号会话的存储键；legacyDismissedKey 记录是否曾用原生登录/登出/过期，防止旧客户端遗留会话在登出后复活。
enum FlybitSessionStorage {
  static let sessionKey = "nodex.native.flybit-session.v1"
  static let legacyDismissedKey = "nodex.native.flybit-legacy-dismissed"
}

private struct APIHTTPError: Error {
  let status: Int
  let message: String
}

/// 原生账号会话只保存在本机加密存储的独立键里，不写入共享客户端状态，也不内嵌任何网页。
struct FlybitSession: Codable {
  var baseUrl: String
  var accessToken: String
  var refreshToken: String
  var expiresAt: String
  var userJSON: String?
}

/// 连接页的导入模型：订阅链接导入 / Flybit（FBoard）账号登录、快捷重置订阅并自动重连。
@MainActor
final class FlybitAccountModel: ObservableObject {
  @Published var mode: ImportMode = .link
  @Published var linkURL = ""
  @Published var linkName = ""
  @Published var baseUrl: String
  @Published var identifier = ""
  @Published var password = ""
  @Published var captchaCode = ""
  @Published private(set) var captchaRequired = false
  @Published private(set) var captchaImageData: Data?
  @Published private(set) var twoFactorChallenge: String?
  @Published var twoFactorCode = ""
  /// 钥匙串里为当前站点保存过的账号（登录表单可一键填充）。
  @Published private(set) var keychainAccounts: [String] = []
  @Published private(set) var session: FlybitSession?
  @Published private(set) var accountSiteName: String?
  @Published private(set) var accountDisplayName: String?
  @Published private(set) var busy = false
  @Published private(set) var notice: String?
  @Published private(set) var errorMessage: String?
  @Published var completedProfileName: String?

  private let secureStore = NodexSecureStore()
  private let sessionKey = FlybitSessionStorage.sessionKey
  private let sharedStateKey = "nodex.client.v1"
  private var captchaChallengeId: String?
  private var subscriptionURL: String?

  init() {
    let legacyDismissed = UserDefaults.standard.bool(forKey: FlybitSessionStorage.legacyDismissedKey)
    let storedSession = Self.loadSession(from: secureStore, key: sessionKey)
      ?? (legacyDismissed ? nil : Self.adoptLegacySession(from: secureStore, sharedKey: sharedStateKey))
    session = storedSession
    if let storedSession {
      baseUrl = storedSession.baseUrl
      accountDisplayName = Self.displayName(from: storedSession)
    } else {
      // 站点地址自动取自现有订阅声明的 FBoard apiUrl；没有时使用已知的 Flybit 官方站点。
      let declared = CoreStore.shared.profiles.first { $0.apiType == "fboard" && ($0.apiUrl ?? "").isEmpty == false }?.apiUrl
        ?? CoreStore.shared.profiles.first { ($0.apiUrl ?? "").isEmpty == false }?.apiUrl
      baseUrl = declared ?? Self.defaultFlybitBaseUrl
    }
    // 默认停留在「订阅链接」；只有用户主动切到 Flybit 账号登录时才准备站点验证码或刷新账号信息。
    mode = .link
  }

  /// 读取钥匙串里当前站点的账号；只有一个时直接填入表单。
  func loadKeychainAccounts() {
    let entries = FlybitKeychain.load(baseUrl: baseUrl)
    keychainAccounts = entries.map(\.identifier)
    if identifier.isEmpty, password.isEmpty, entries.count == 1 {
      identifier = entries[0].identifier
      password = entries[0].password
    }
  }

  /// 用钥匙串里指定账号填充用户名与密码。
  func fillFromKeychain(_ account: String) {
    guard let entry = FlybitKeychain.load(baseUrl: baseUrl).first(where: { $0.identifier == account }) else { return }
    identifier = entry.identifier
    password = entry.password
  }

  /// 用户切到 Flybit 账号登录页时按需准备内容，避免打开导入弹窗就发请求/转圈。
  func prepareWhenSelected() {
    guard !busy else { return }
    if let session {
      if accountSiteName == nil { Task { await refreshAccount(silent: true) } }
      _ = session
    } else if !baseUrl.isEmpty, captchaChallengeId == nil, captchaImageData == nil {
      Task { await prepareSite(silent: false) }
    }
  }

  static let defaultFlybitBaseUrl = "https://www.fastfastfast.best"

  // MARK: - 表单动作

  func importLink() {
    let target = linkURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: target), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else {
      errorMessage = "请输入有效的 http/https 订阅链接"
      return
    }
    guard !busy else { return }
    guard !CoreStore.shared.autoUpdateRunning else {
      errorMessage = "正在更新订阅，请稍后重试"
      return
    }
    busy = true
    errorMessage = nil
    notice = nil
    Task {
      defer { busy = false }
      do {
        let name = linkName.trimmingCharacters(in: .whitespacesAndNewlines)
        let knownIds = Set(CoreStore.shared.profiles.map(\.id))
        let knownURLs = Set(CoreStore.shared.profiles.compactMap { $0.url.map { CoreStore.normalizedSubscriptionURL($0) ?? $0 } })
        let normalizedTarget = CoreStore.normalizedSubscriptionURL(target) ?? target
        let existed = knownURLs.contains(normalizedTarget)
        let profile = try await CoreStore.shared.importSubscription(urlString: target, suggestedName: name.isEmpty ? nil : name, kind: "subscription")
        let started = await CoreStore.shared.applyImportedProfile(profile.id)
        let stamp = Self.timeStamp()
        let action = (existed || knownIds.contains(profile.id)) ? "已更新" : "已导入"
        notice = started ? "\(action)并连接：\(profile.name) · \(stamp)" : "\(action)并设为当前：\(profile.name) · \(stamp)（连接未启动，请查看提示）"
        completedProfileName = profile.name
        linkURL = ""
        linkName = ""
      } catch {
        errorMessage = Self.message(error)
      }
    }
  }

  func loadCaptcha() {
    guard !busy else { return }
    Task { await prepareSite(silent: false) }
  }

  /// 准备登录站点：读取站点验证码配置并按需加载图形验证码；silent 模式不打扰用户。
  private func prepareSite(silent: Bool) async {
    guard !busy else { return }
    busy = true
    if !silent { errorMessage = nil }
    defer { busy = false }
    if !silent { notice = nil; errorMessage = nil }
    do {
      let base = try Self.normalizeBase(baseUrl)
      baseUrl = base
      let guest = try await publicRequest(base: base, path: "/api/guest/config")
      let provider = (guest as? [String: Any])?["captcha_provider"] as? String
      let captcha = try await publicRequest(base: base, path: "/api/guest/captcha")
      let dictionary = captcha as? [String: Any] ?? [:]
      captchaChallengeId = (dictionary["challenge_id"] as? String) ?? (dictionary["key"] as? String) ?? (dictionary["captcha_id"] as? String)
      captchaImageData = Self.decodeDataURL((dictionary["image_data"] as? String) ?? (dictionary["image"] as? String) ?? (dictionary["captcha_image"] as? String) ?? (dictionary["svg"] as? String))
      captchaCode = ""
      captchaRequired = (provider != nil && provider != "none") || captchaImageData != nil || captchaChallengeId != nil
      if !silent { notice = provider == "none" ? "站点无需图形验证码，可直接登录" : "已加载站点信息" }
    } catch {
      if !silent { errorMessage = "获取验证码失败：\(Self.message(error))" }
    }
  }

  func login() {
    guard !busy else { return }
    let trimmedBase = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    let account = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedBase.isEmpty else {
      errorMessage = "未配置 Flybit 登录站点，请先导入 Flybit 订阅后重试"
      return
    }
    guard !account.isEmpty, !password.isEmpty else {
      errorMessage = "请填写用户名或邮箱和密码"
      return
    }
    if captchaRequired, captchaCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      errorMessage = "请输入图形验证码（看不清可点「换一张」）"
      return
    }
    busy = true
    errorMessage = nil
    notice = nil
    Task {
      defer { busy = false }
      do {
        let base = try Self.normalizeBase(trimmedBase)
        baseUrl = base
        var body: [String: Any] = ["identifier": account, "password": password]
        if let challenge = captchaChallengeId { body["challenge_id"] = challenge }
        let token = captchaCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty { body["captcha_token"] = token }
        let result = try await publicRequest(base: base, path: "/api/auth/login", body: body)
        guard let dictionary = result as? [String: Any] else { throw FlybitAccountError(message: "登录响应格式无效") }
        if dictionary["requires_two_factor"] as? Bool == true {
          guard let token = dictionary["challenge_token"] as? String, !token.isEmpty else {
            throw FlybitAccountError(message: "服务器要求两步验证但未返回有效挑战")
          }
          twoFactorChallenge = token
          twoFactorCode = ""
          notice = "请输入验证器中的两步验证码"
          return
        }
        try acceptLogin(base: base, result: dictionary)
        if !password.isEmpty {
          FlybitKeychain.save(baseUrl: base, identifier: identifier.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
        }
        password = ""
        captchaCode = ""
        try await finishLogin()
      } catch {
        errorMessage = Self.message(error)
        // 验证码通常一次性消费，登录失败后自动换一张，避免用户用旧图反复提交。
        if captchaRequired { await reloadCaptchaOnly() }
      }
    }
  }

  /// 登录失败后仅刷新图形验证码挑战，不改动 busy/提示文案。
  private func reloadCaptchaOnly() async {
    do {
      let base = try Self.normalizeBase(baseUrl)
      let captcha = try await publicRequest(base: base, path: "/api/guest/captcha")
      let dictionary = captcha as? [String: Any] ?? [:]
      let newChallenge = (dictionary["challenge_id"] as? String) ?? (dictionary["key"] as? String) ?? (dictionary["captcha_id"] as? String)
      let newImage = Self.decodeDataURL((dictionary["image_data"] as? String) ?? (dictionary["image"] as? String) ?? (dictionary["captcha_image"] as? String) ?? (dictionary["svg"] as? String))
      if newChallenge != nil || newImage != nil {
        captchaChallengeId = newChallenge
        captchaImageData = newImage
        captchaRequired = true
        captchaCode = ""
      }
    } catch {
      // 保留原始登录错误；用户可手动点「换一张」重试。
    }
  }

  func submitTwoFactor() {
    guard !busy, let challenge = twoFactorChallenge else { return }
    let code = twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !code.isEmpty else {
      errorMessage = "请输入两步验证码"
      return
    }
    let base = session?.baseUrl ?? (try? Self.normalizeBase(baseUrl)) ?? baseUrl
    busy = true
    errorMessage = nil
    Task {
      defer { busy = false }
      do {
        let result = try await publicRequest(base: base, path: "/api/auth/2fa/login", body: ["challenge_token": challenge, "code": code])
        guard let dictionary = result as? [String: Any] else { throw FlybitAccountError(message: "两步验证响应格式无效") }
        try acceptLogin(base: base, result: dictionary)
        if !password.isEmpty {
          FlybitKeychain.save(baseUrl: base, identifier: identifier.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
        }
        twoFactorChallenge = nil
        twoFactorCode = ""
        password = ""
        captchaCode = ""
        try await finishLogin()
      } catch {
        errorMessage = Self.message(error)
      }
    }
  }

  func cancelTwoFactor() {
    twoFactorChallenge = nil
    twoFactorCode = ""
    errorMessage = nil
  }

  /// 登录后一键重置：重新读取账户订阅地址 → 下载最新配置 → 更新/新增为当前配置 → 自动重连。
  /// 登录后/手动重置共用：读取账户当前订阅链接 → 下载最新配置 → 账号订阅去重接管 → 设为当前并重连。
  private func performSubscriptionSync() async throws -> (name: String, started: Bool) {
    guard !CoreStore.shared.autoUpdateRunning else { throw FlybitAccountError(message: "正在后台更新订阅，请稍后重试") }
    let account = try await authorizedRequest(path: "/api/user/account")
    guard let dictionary = account as? [String: Any] else { throw FlybitAccountError(message: "账户响应格式无效") }
    applyAccount(dictionary)
    guard let raw = dictionary["subscription_url"] as? String, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw FlybitAccountError(message: "账户没有返回订阅地址，请联系站点确认套餐状态")
    }
    guard let subscription = Self.withClashFormat(raw) else {
      throw FlybitAccountError(message: "账户返回的订阅地址格式无效")
    }
    let siteName = (dictionary["site_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? accountSiteName
    let profile = try await CoreStore.shared.importSubscription(urlString: subscription.absoluteString, suggestedName: siteName, kind: "fboard")
    let started = await CoreStore.shared.applyImportedProfile(profile.id)
    return (profile.name, started)
  }

  func syncSubscription() {
    guard !busy else { return }
    guard session != nil else {
      errorMessage = "请先登录 Flybit 账号"
      return
    }
    busy = true
    errorMessage = nil
    notice = nil
    Task {
      defer { busy = false }
      do {
        let result = try await performSubscriptionSync()
        notice = result.started ? "订阅已重置，正在使用最新配置重连：\(result.name)" : "订阅已重置并设为当前：\(result.name)（连接未启动，请查看提示）"
        completedProfileName = result.name
      } catch {
        errorMessage = Self.message(error)
      }
    }
  }

  func logout() {
    guard !busy else { return }
    try? secureStore.remove(sessionKey)
    // 记住用户已退出：即便旧客户端共享状态里仍留有 session，也不再接管或用于后台更新。
    UserDefaults.standard.set(true, forKey: FlybitSessionStorage.legacyDismissedKey)
    session = nil
    accountSiteName = nil
    accountDisplayName = nil
    subscriptionURL = nil
    twoFactorChallenge = nil
    password = ""
    CoreStore.shared.refreshFlybitSessionState()
    notice = "已退出 Flybit 账号（仅清除本机登录状态）"
    errorMessage = nil
  }

  // MARK: - 登录请求与账户信息

  private func finishLogin() async throws {
    mode = .flybit
    notice = "登录成功，正在自动获取并导入订阅…"
    do {
      // 首次登录自动获取订阅链接并添加/更新当前订阅；账号订阅优先接管同链接的链接订阅。
      let result = try await performSubscriptionSync()
      notice = result.started ? "登录成功，已自动获取订阅并连接：\(result.name)" : "登录成功，已自动获取并设为当前订阅：\(result.name)（连接未启动，请查看提示）"
      errorMessage = nil
      completedProfileName = result.name
    } catch {
      notice = "登录成功"
      errorMessage = "自动获取订阅失败：\(Self.message(error))；可稍后点「重置订阅并重连」重试"
    }
  }

  private func refreshAccount(silent: Bool) async {
    do {
      let result = try await authorizedRequest(path: "/api/user/account")
      if let dictionary = result as? [String: Any] {
        applyAccount(dictionary)
        if !silent { notice = "账户信息已刷新" }
      }
    } catch {
      if !silent { errorMessage = Self.message(error) }
    }
  }

  private func applyAccount(_ dictionary: [String: Any]) {
    if let site = dictionary["site_name"] as? String, !site.isEmpty { accountSiteName = site }
    if let url = dictionary["subscription_url"] as? String, !url.isEmpty { subscriptionURL = url }
    if let session { accountDisplayName = Self.displayName(from: session) }
  }

  private func acceptLogin(base: String, result: [String: Any]) throws {
    guard let access = result["access_token"] as? String, !access.isEmpty,
          let refresh = result["refresh_token"] as? String, !refresh.isEmpty,
          let expires = result["expires_at"] as? String, !expires.isEmpty else {
      throw FlybitAccountError(message: "登录响应缺少凭证字段")
    }
    var userJSON: String?
    if let user = result["user"] as? [String: Any], JSONSerialization.isValidJSONObject(user),
       let data = try? JSONSerialization.data(withJSONObject: user) {
      userJSON = String(data: data, encoding: .utf8)
    }
    let next = FlybitSession(baseUrl: base, accessToken: access, refreshToken: refresh, expiresAt: expires, userJSON: userJSON)
    var value: [String: Any] = ["baseUrl": base, "accessToken": access, "refreshToken": refresh, "expiresAt": expires]
    if let userJSON { value["userJSON"] = userJSON }
    try secureStore.write(sessionKey, value: value)
    UserDefaults.standard.set(true, forKey: FlybitSessionStorage.legacyDismissedKey)
    session = next
    accountDisplayName = Self.displayName(from: next)
    CoreStore.shared.refreshFlybitSessionState()
  }

  /// 始终优先读取加密存储里的最新会话，避免定时更新等其他路径续签后本对象仍拿旧令牌。
  private func currentStoredSession() -> FlybitSession? {
    if let stored = Self.loadSession(from: secureStore, key: sessionKey) {
      session = stored
      accountDisplayName = Self.displayName(from: stored)
      return stored
    }
    return session
  }

  private func authorizedRequest(path: String, method: String? = nil, body: [String: Any]? = nil) async throws -> Any {
    guard var active = currentStoredSession() else { throw FlybitAccountError(message: "请先登录 Flybit 账号") }
    if let expires = Self.parseDate(active.expiresAt), expires.timeIntervalSinceNow <= 120 {
      active = try await refreshSession(active)
    }
    do {
      return try await apiRequest(base: active.baseUrl, path: path, method: method, body: body, token: active.accessToken)
    } catch let error as APIHTTPError where error.status == 401 {
      // 401 可能因为别的任务刚续签：存储中的令牌已变则直接用新令牌重试，不重复消耗 refresh token。
      if let latest = Self.loadSession(from: secureStore, key: sessionKey), latest.accessToken != active.accessToken || latest.refreshToken != active.refreshToken {
        session = latest
        return try await apiRequest(base: latest.baseUrl, path: path, method: method, body: body, token: latest.accessToken)
      }
      let refreshed = try await refreshSession(active)
      return try await apiRequest(base: refreshed.baseUrl, path: path, method: method, body: body, token: refreshed.accessToken)
    }
  }

  /// 进行中的续签任务：并发调用共享同一个结果，避免两个任务同时携带同一个 refresh token
  /// 请求续签——部分服务器对“重复使用旧 refresh token”会直接吊销整个会话。
  private var inFlightRefresh: Task<FlybitSession, Error>?

  private func refreshSession(_ active: FlybitSession) async throws -> FlybitSession {
    // 另一个任务可能已经完成续签：直接采用存储里的新会话。
    if let latest = Self.loadSession(from: secureStore, key: sessionKey),
       latest.accessToken != active.accessToken || latest.refreshToken != active.refreshToken {
      session = latest
      accountDisplayName = Self.displayName(from: latest)
      return latest
    }
    if let running = inFlightRefresh { return try await running.value }
    let running = Task<FlybitSession, Error> { [weak self, active] () -> FlybitSession in
      guard let self else { throw FlybitAccountError(message: "账户模型已释放") }
      do {
        let result = try await self.apiRequest(base: active.baseUrl, path: "/api/auth/refresh", method: "POST", body: ["refresh_token": active.refreshToken], token: nil)
        guard let dictionary = result as? [String: Any] else { throw FlybitAccountError(message: "续签响应格式无效") }
        try self.acceptLogin(base: active.baseUrl, result: dictionary)
        guard let next = self.session else { throw FlybitAccountError(message: "续签未返回有效会话") }
        return next
      } catch let error as APIHTTPError where error.status == 401 {
        // 仅当存储里仍是本次失败的旧 refresh token 时才清除会话；若已被其他任务更新则直接采用。
        if let latest = Self.loadSession(from: self.secureStore, key: self.sessionKey), latest.refreshToken != active.refreshToken {
          self.session = latest
          self.accountDisplayName = Self.displayName(from: latest)
          return latest
        }
        try? self.secureStore.remove(self.sessionKey)
        UserDefaults.standard.set(true, forKey: FlybitSessionStorage.legacyDismissedKey)
        self.session = nil
        self.accountSiteName = nil
        self.accountDisplayName = nil
        CoreStore.shared.refreshFlybitSessionState()
        let detail = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        CoreStore.shared.flash(detail.isEmpty
          ? "Flybit 登录已过期（服务端拒绝续签），请重新登录 Flybit 账号"
          : "Flybit 登录已过期（服务端：\(detail)），请重新登录")
        throw FlybitAccountError(message: "登录已过期，请重新登录 Flybit 账号")
      }
    }
    inFlightRefresh = running
    defer { inFlightRefresh = nil }
    return try await running.value
  }

  // MARK: - HTTP 基础

  private func publicRequest(base: String, path: String, method: String? = nil, body: [String: Any]? = nil) async throws -> Any {
    try await apiRequest(base: base, path: path, method: method, body: body, token: nil)
  }

  private func apiRequest(base: String, path: String, method: String? = nil, body: [String: Any]? = nil, token: String?) async throws -> Any {
    guard let url = URL(string: base + path) else { throw FlybitAccountError(message: "请求地址无效") }
    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    request.httpMethod = method ?? (body == nil ? "GET" : "POST")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
    request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
    if let body {
      guard JSONSerialization.isValidJSONObject(body) else { throw FlybitAccountError(message: "请求参数无效") }
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await URLSession.shared.data(for: request)
    } catch {
      // 超时等瞬时网络错误自动重试一次。
      do {
        (data, response) = try await URLSession.shared.data(for: request)
      } catch {
        throw FlybitAccountError(message: "网络请求失败：\(error.localizedDescription)（请检查网络或稍后重试）")
      }
    }
    guard let http = response as? HTTPURLResponse else { throw FlybitAccountError(message: "服务器没有返回有效响应") }
    var bodyDictionary: [String: Any]?
    if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      bodyDictionary = object
    } else if let text = String(data: data, encoding: .utf8), text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, http.statusCode == 401 {
      bodyDictionary = [:]
    } else {
      let fallback = http.statusCode == 403 ? "访问被拒绝（403）" : "服务器响应格式无效（HTTP \(http.statusCode)）"
      throw (http.statusCode == 401) ? APIHTTPError(status: 401, message: fallback) : FlybitAccountError(message: fallback)
    }
    let dictionary = bodyDictionary ?? [:]
    let message = (dictionary["message"] as? String).map { String($0.prefix(400)) }
    if http.statusCode == 401 {
      throw APIHTTPError(status: 401, message: message ?? "登录已失效")
    }
    if !(200..<300).contains(http.statusCode) {
      throw FlybitAccountError(message: message ?? "请求失败（HTTP \(http.statusCode)）")
    }
    if let code = dictionary["code"] as? Int, code != 0 {
      throw FlybitAccountError(message: message ?? "请求失败（\(code)）")
    }
    return dictionary["data"] ?? [:]
  }

  // MARK: - 工具

  static func normalizeBase(_ raw: String) throws -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 4096, let components = URLComponents(string: trimmed),
          let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
          components.query == nil, components.fragment == nil else {
      throw FlybitAccountError(message: "站点地址需为不含路径、查询参数或凭证的 http/https 网址")
    }
    let path = components.path
    guard path.isEmpty || path == "/" else {
      throw FlybitAccountError(message: "站点地址请只填写网站来源，不要带路径")
    }
    let port = components.port.map { ":\($0)" } ?? ""
    return "\(scheme)://\(host.lowercased())\(port)"
  }

  private static func withClashFormat(_ raw: String) -> URL? {
    guard var components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
          let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = components.host, !host.isEmpty, components.user == nil, components.password == nil else { return nil }
    var items = components.queryItems ?? []
    items.removeAll { $0.name == "format" }
    items.append(URLQueryItem(name: "format", value: "clash_meta"))
    components.queryItems = items
    return components.url
  }

  private static func timeStamp() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm:ss"
    return formatter.string(from: Date())
  }

  private static func parseDate(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
  }

  private static func message(_ error: Error) -> String {
    if let error = error as? FlybitAccountError { return error.message }
    if let error = error as? APIHTTPError { return error.message }
    return error.localizedDescription
  }

  private static func decodeDataURL(_ raw: String?) -> Data? {
    guard let raw, !raw.isEmpty else { return nil }
    if let comma = raw.firstIndex(of: ","), raw[..<comma].hasPrefix("data:image") {
      let meta = raw[..<comma]
      let payload = String(raw[raw.index(after: comma)...])
      if meta.contains("base64") { return Data(base64Encoded: payload) }
      return payload.removingPercentEncoding?.data(using: .utf8)
    }
    if raw.hasPrefix("<svg") { return raw.data(using: .utf8) }
    return Data(base64Encoded: raw)
  }

  private static func displayName(from session: FlybitSession) -> String? {
    guard let json = session.userJSON, let data = json.data(using: .utf8),
          let user = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    for key in ["username", "name", "email", "nickname"] {
      if let value = user[key] as? String, !value.isEmpty { return value }
    }
    return nil
  }

  private static func loadSession(from store: NodexSecureStore, key: String) -> FlybitSession? {
    guard let value = try? store.read(key) as? [String: Any],
          let base = value["baseUrl"] as? String, let access = value["accessToken"] as? String, !access.isEmpty,
          let refresh = value["refreshToken"] as? String, let expires = value["expiresAt"] as? String else { return nil }
    return FlybitSession(baseUrl: base, accessToken: access, refreshToken: refresh, expiresAt: expires, userJSON: value["userJSON"] as? String)
  }

  /// 兼容旧客户端已有的 FBoard 登录态（只读取并另存到原生键，不修改共享状态）。
  private static func adoptLegacySession(from store: NodexSecureStore, sharedKey: String) -> FlybitSession? {
    guard let raw = try? store.read(sharedKey) as? [String: Any],
          let legacy = raw["session"] as? [String: Any],
          let base = legacy["baseUrl"] as? String, let access = legacy["accessToken"] as? String, !access.isEmpty,
          let refresh = legacy["refreshToken"] as? String, let expires = legacy["expiresAt"] as? String,
          let user = legacy["user"] as? [String: Any], JSONSerialization.isValidJSONObject(user),
          let data = try? JSONSerialization.data(withJSONObject: user) else { return nil }
    let json = String(data: data, encoding: .utf8)
    return FlybitSession(baseUrl: base, accessToken: access, refreshToken: refresh, expiresAt: expires, userJSON: json)
  }
}

/// 自绘胶囊页签：保证“Flybit 账号登录”完整显示，不被系统 segmented 控件截断。
private struct ImportModeCapsule: View {
  let selected: ImportMode
  let enabled: Bool
  let onSelect: (ImportMode) -> Void

  var body: some View {
    HStack(spacing: 2) {
      ForEach(ImportMode.allCases) { mode in
        Button(action: { if enabled { onSelect(mode) } }) {
          Text(mode.title)
            .font(.system(size: 12.5, weight: selected == mode ? .semibold : .medium))
            .foregroundStyle(selected == mode ? Color.white : Color.primary)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().fill(selected == mode ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected == mode ? .isSelected : [])
      }
    }
    .padding(3)
    .background(Capsule().fill(Color.primary.opacity(0.065)))
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
    .opacity(enabled ? 1 : 0.6)
  }
}

// MARK: - 连接页导入卡片

struct SubscriptionImportCard: View {
  @EnvironmentObject private var store: CoreStore
  @StateObject private var model = FlybitAccountModel()
  var onImported: ((String) -> Void)?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        NodexSectionTitle("导入与连接")
        Spacer()
        ImportModeCapsule(selected: model.mode, enabled: !model.busy) { next in
          if model.mode != next { model.mode = next }
        }
      }
      if let error = model.errorMessage {
        NodexNotice(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange)
      }
      if let notice = model.notice {
        NodexNotice(symbol: "checkmark.circle.fill", text: notice, tint: .green)
      }
      switch model.mode {
      case .link: linkForm
      case .flybit: flybitForm
      case .file: localFileForm
      }
    }
    .nodexCard(padding: 18)
    .onChange(of: model.completedProfileName) { _, name in
      if let name { onImported?(name) }
    }
    .onChange(of: model.mode) { _, newMode in
      if newMode == .flybit { model.prepareWhenSelected() }
    }
  }

  private var localFileForm: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Button("选择本地 YAML 文件…") { pickLocalFile() }
          .buttonStyle(.borderedProminent)
          .disabled(model.busy)
        Spacer()
      }
      Text("来源：本地文件（YAML），只读本地、不上传")
        .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76))
    }
  }

  private func pickLocalFile() {
    let panel = NSOpenPanel()
    panel.title = "选择本地代理配置文件"
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [UTType(filenameExtension: "yaml"), UTType(filenameExtension: "yml"), .plainText, .json].compactMap { $0 }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let data = try Data(contentsOf: url)
      guard data.count <= 20 * 1024 * 1024 else { store.flash("配置文件过大（超过 20MB），已取消导入"); return }
      guard let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        store.flash("无法读取配置文件：内容为空或不是 UTF-8 文本")
        return
      }
      let name = url.deletingPathExtension().lastPathComponent
      store.addLocalConfig(name: name, config: text)
      onImported?(name)
    } catch {
      store.flash("读取本地配置文件失败：\(error.localizedDescription)")
    }
  }

  /// 已登录副标题：始终以“已登录”开头，站点名与账号名只作为附加信息显示。
  private func accountSubtitle(_ session: FlybitSession) -> String {
    var parts = ["已登录"]
    if let site = model.accountSiteName?.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty { parts.append(site) }
    if let name = model.accountDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { parts.append(name) }
    if parts.count == 1 {
      if let host = URL(string: session.baseUrl)?.host, !host.isEmpty { parts.append(host) }
    }
    return parts.joined(separator: " · ")
  }

  private var linkForm: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("订阅链接（http/https）", text: $model.linkURL)
        .textFieldStyle(.roundedBorder)
        .disabled(model.busy)
      TextField("名称（可选）", text: $model.linkName)
        .textFieldStyle(.roundedBorder)
        .disabled(model.busy)
      HStack(spacing: 12) {
        Button(model.busy ? "正在导入…" : "导入并连接") { model.importLink() }
          .buttonStyle(.borderedProminent)
          .disabled(model.busy || model.linkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if model.busy { ProgressView().controlSize(.small) }
        Spacer()
      }
      Text("来源：订阅链接，下载后设为当前并连接")
        .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76))
    }
  }

  @ViewBuilder private var flybitForm: some View {
    if let session = model.session {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
          Image(systemName: "person.crop.circle.fill").font(.system(size: 26)).foregroundStyle(Color.accentColor)
          VStack(alignment: .leading, spacing: 2) {
            // 标题固定为“Flybit 账号”，不随账户返回的 site_name 改变而丢掉“账号”二字。
            Text("Flybit 账号").font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
            Text(accountSubtitle(session))
              .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.78)).lineLimit(1).truncationMode(.middle)
          }
          Spacer()
        }
        HStack(spacing: 10) {
          Button(model.busy ? "正在重置…" : "重置订阅并重连") { model.syncSubscription() }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy)
          Button("退出登录") { model.logout() }
            .buttonStyle(.bordered)
            .disabled(model.busy)
          if model.busy { ProgressView().controlSize(.small) }
          Spacer()
        }
        Text("来源：Flybit 账号，优先级高于订阅链接")
          .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76))
      }
    } else if model.twoFactorChallenge != nil {
      VStack(alignment: .leading, spacing: 10) {
        Text("两步验证").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        TextField("验证器中的 6 位验证码", text: $model.twoFactorCode)
          .textFieldStyle(.roundedBorder)
          .disabled(model.busy)
        HStack(spacing: 10) {
          Button("验证并登录") { model.submitTwoFactor() }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy)
          Button("返回") { model.cancelTwoFactor() }
            .buttonStyle(.bordered)
            .disabled(model.busy)
        }
      }
    } else {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Image(systemName: "building.2.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
          Text("选择需要登录的机场").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.82))
          Text("Flybit").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
            .padding(.horizontal, 10).padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.13), in: Capsule())
          if model.busy && model.captchaImageData == nil { ProgressView().controlSize(.small) }
        }
        HStack(spacing: 10) {
          TextField("用户名或邮箱", text: $model.identifier)
            .textFieldStyle(.roundedBorder)
          SecureField("密码", text: $model.password)
            .textFieldStyle(.roundedBorder)
        }
        .disabled(model.busy)
        if model.captchaRequired {
          HStack(alignment: .center, spacing: 10) {
            if let data = model.captchaImageData, let image = NSImage(data: data) {
              Image(nsImage: image).resizable().scaledToFit().frame(height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
            }
            TextField("图形验证码", text: $model.captchaCode)
              .textFieldStyle(.roundedBorder)
              .disabled(model.busy)
          }
        }
        Text("来源：Flybit 账号，登录后自动获取并导入")
          .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76))
        HStack(spacing: 10) {
          Button(model.busy ? "正在登录…" : "登录 Flybit 账号") { model.login() }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || model.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.password.isEmpty)
          Button(model.captchaRequired ? "换一张" : "获取验证码") { model.loadCaptcha() }
            .buttonStyle(.bordered)
            .disabled(model.busy || model.baseUrl.isEmpty)
          if model.busy { ProgressView().controlSize(.small) }
          Spacer()
        }
        if model.keychainAccounts.count > 1 {
          HStack(spacing: 8) {
            Text("钥匙串账号").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.78))
            ForEach(model.keychainAccounts, id: \.self) { account in
              Button(account) { model.fillFromKeychain(account) }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(model.busy)
            }
            Spacer(minLength: 0)
          }
        }
        Text("登录后自动导入并设为当前订阅。")
          .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76))
      }
      .onAppear { model.loadKeychainAccounts() }
    }
  }
}
