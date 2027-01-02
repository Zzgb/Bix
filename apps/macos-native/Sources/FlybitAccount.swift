import AppKit
import Combine
import Foundation
import LocalAuthentication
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

/// 账号订阅「登录取订阅链接」的用途：首次添加、重新获取（取账号当前链接替换本地订阅）、
/// 重置获取（先调服务器重置接口，再取新链接替换本地订阅）。
enum AccountLinkPurpose {
  case add
  case refetch
  case reset
}

struct FlybitAccountError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// Flybit 登录凭据的钥匙串访问：统一使用固定服务名 io.github.zzgb.bix 保存账号密码，
/// 不按站点/服务商区分，多个面板的账号都在同一个服务名下；应用只读写自己的服务名条目，不碰其他条目。
enum FlybitKeychain {
  /// 读取已保存的账号名列表（只读属性、不读取密码，不会触发系统授权弹窗）。
  static func accounts() -> [String] {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
    return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
  }

  /// 固定服务名：所有面板的登录凭据统一存这里。
  static let service = "io.github.zzgb.bix"

  enum PasswordResult {
    case success(String)
    case notFound
    case failure
  }

  /// 读取指定账号的密码；调用前必须先通过系统身份验证（触控 ID / 系统密码）。
  /// 区分「钥匙串里没有这条记录」与「读取失败/被系统拒绝」，便于给出准确提示。
  static func password(account: String) -> PasswordResult {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return .notFound }
    guard status == errSecSuccess, let data = result as? Data, let text = String(data: data, encoding: .utf8) else { return .failure }
    return .success(text)
  }

  /// 保存/更新账号密码到登录钥匙串（通用密码项，本机可访问）。已存在同账号记录时更新密码。
  /// 同一账号在多个面板使用同一密码时天然共享一条记录，与浏览器保存密码的习惯一致。
  static func savePassword(account: String, password: String) -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let update: [String: Any] = [kSecValueData as String: Data(password.utf8)]
    let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
    if status == errSecSuccess { return true }
    guard status == errSecItemNotFound else { return false }
    var add = query
    add[kSecValueData as String] = Data(password.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }

  /// 旧版本曾把 CloudFlare 中转占位符当账号写进钥匙串；保存真实凭据时顺手清掉旧占位记录。
  static func deleteLegacyPlaceholderCredential() {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "CloudFlare_OHTTP_Relay",
    ]
    SecItemDelete(query as CFDictionary)
  }
}

/// 历史遗留的会话存储键：账号登录状态不再保存，仅用于启动时清理旧的会话记录与旧键。
enum FlybitSessionStorage {
  static let sessionKey = "nodex.native.flybit-session.v1"
  static let legacyDismissedKey = "nodex.native.flybit-legacy-dismissed"
}

private struct APIHTTPError: Error {
  let status: Int
  let message: String
}

/// 连接页的导入模型：订阅链接导入 / Flybit（FBoard）账号登录。
/// 账号登录只用于当场获取订阅链接：令牌只存在内存里，不写入任何存储，关闭弹窗或重启后不保留登录状态。
/// 登录凭据（账号密码）可经用户同意保存进登录钥匙串（固定服务名 io.github.zzgb.bix，不按服务商区分）。
@MainActor
final class FlybitAccountModel: ObservableObject {
  @Published var mode: ImportMode = .link
  @Published var linkURL = ""
  @Published var linkName = ""
  /// 首次添加账号订阅时的可选名称（留空则用账号站点名）；重新获取/重置获取保留原订阅名称，不使用它。
  @Published var accountName = ""
  @Published var baseUrl: String
  @Published var identifier = ""
  @Published var password = ""
  @Published var captchaCode = ""
  @Published private(set) var captchaRequired = false
  @Published private(set) var captchaImageData: Data?
  @Published private(set) var twoFactorChallenge: String?
  @Published var twoFactorCode = ""
  /// 钥匙串里为当前站点保存过的账号（登录表单可用触控 ID 一键填入）。
  @Published private(set) var keychainAccounts: [String] = []
  /// 正在等待系统身份验证（触控 ID）或读取钥匙串。
  @Published private(set) var keychainBusy = false
  @Published private(set) var busy = false
  @Published private(set) var errorMessage: String?
  @Published var completedProfileName: String?

  let purpose: AccountLinkPurpose
  /// 重新获取/重置获取的目标订阅 id。
  private let targetProfileId: String?
  private var captchaChallengeId: String?
  /// 登录得到的访问令牌与账号绑定：只在本次弹窗的内存中使用，操作结束即清空，不落盘。
  private var pendingToken: String?
  private var pendingBase: String?
  private var pendingBinding: AccountBinding?
  /// 本次登录使用的账号与密码（仅内存）：登录成功后用于「保存到钥匙串」询问，之后立即清空。
  private var pendingAccount: String?
  private var pendingPassword: String?

  init(initialMode: ImportMode = .link, purpose: AccountLinkPurpose = .add, targetProfileId: String? = nil, initialSite: String? = nil) {
    self.purpose = purpose
    self.targetProfileId = targetProfileId
    if let initialSite, !initialSite.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      baseUrl = initialSite
    } else {
      // 站点地址自动取自现有订阅声明的 FBoard apiUrl；没有时使用已知的 Flybit 官方站点。
      let declared = CoreStore.shared.profiles.first { $0.apiType == "fboard" && ($0.apiUrl ?? "").isEmpty == false }?.apiUrl
        ?? CoreStore.shared.profiles.first { ($0.apiUrl ?? "").isEmpty == false }?.apiUrl
      baseUrl = declared ?? Self.defaultFlybitBaseUrl
    }
    mode = initialMode
  }

  /// 重新获取/重置获取的说明文字；首次添加不需要。
  var purposeHint: String? {
    switch purpose {
    case .add: return nil
    case .refetch: return "重新登录获取订阅链接：取账号当前的订阅链接替换本地订阅，保留订阅名称与在列表中的位置。"
    case .reset: return "重置订阅链接：登录后会先重置账号的订阅链接，再用新链接替换本地订阅。"
    }
  }

  /// 读取钥匙串里当前站点已保存的账号名；密码不在这里读取，要等用户通过触控 ID/系统认证后再填入。
  func loadKeychainAccounts() {
    let accounts = FlybitKeychain.accounts()
    if accounts != keychainAccounts { keychainAccounts = accounts }
  }

  /// 指纹一键输入：先让系统验证身份（触控 ID，必要时回退到系统密码），通过后再从登录钥匙串读取该账号密码并填入账号与密码框。
  func fillFromKeychainWithBiometrics(_ account: String) {
    guard !busy, !keychainBusy else { return }
    keychainBusy = true
    errorMessage = nil
    Task {
      defer { keychainBusy = false }
      switch await Self.authenticateForKeychain(reason: "验证身份以填入 Flybit 账号密码") {
      case .cancelled:
        return
      case .failed:
        errorMessage = "未能通过系统身份验证，未填入账号密码"
        return
      case .authorized:
        break
      }
      switch FlybitKeychain.password(account: account) {
      case .success(let saved):
        identifier = account
        password = saved
      case .notFound:
        errorMessage = "登录钥匙串里没有找到该账号的密码，请手动输入密码"
        loadKeychainAccounts()
      case .failure:
        errorMessage = "读取登录钥匙串失败，请手动输入密码"
      }
    }
  }

  private enum KeychainAuthResult { case authorized, cancelled, failed }

  /// 调起系统自带的身份验证：优先触控 ID；不可用或被锁定时回退到系统密码验证。
  private static func authenticateForKeychain(reason: String) async -> KeychainAuthResult {
    let biometric = LAContext()
    biometric.localizedCancelTitle = "取消"
    biometric.localizedFallbackTitle = "输入登录密码"
    var authError: NSError?
    if biometric.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) {
      do {
        _ = try await biometric.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        return .authorized
      } catch let error as LAError {
        if error.code == .userCancel || error.code == .systemCancel || error.code == .appCancel { return .cancelled }
        // 指纹锁定等其他错误：继续尝试系统密码验证。
      } catch {
        return .failed
      }
    }
    let fallback = LAContext()
    fallback.localizedCancelTitle = "取消"
    var fallbackError: NSError?
    guard fallback.canEvaluatePolicy(.deviceOwnerAuthentication, error: &fallbackError) else { return .failed }
    do {
      _ = try await fallback.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
      return .authorized
    } catch let error as LAError {
      if error.code == .userCancel || error.code == .systemCancel || error.code == .appCancel { return .cancelled }
      return .failed
    } catch {
      return .failed
    }
  }

  /// 用户切到 Flybit 账号登录页时按需准备内容，避免打开导入弹窗就发请求/转圈。
  func prepareWhenSelected() {
    guard !busy else { return }
    if !baseUrl.isEmpty, captchaChallengeId == nil, captchaImageData == nil {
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
    Task {
      defer { busy = false }
      do {
        let name = linkName.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = try await CoreStore.shared.importSubscription(urlString: target, suggestedName: name.isEmpty ? nil : name, kind: "subscription", nameIsUserChosen: !name.isEmpty)
        let profile = result.profile
        let started = await CoreStore.shared.applyImportedProfile(profile.id)
        let stamp = Self.timeStamp()
        if result.keptExistingBinding {
          // 命中账号订阅：不新增、不改来源与账号绑定，只同步配置。
          CoreStore.shared.notify(.accountImportCollision, "此订阅链接已存在于「\(profile.name)」并绑定账号 \(Self.bindingLabel(profile))，无法新增，已同步该订阅")
        } else if result.created {
          CoreStore.shared.logEvent(started ? "已导入订阅「\(profile.name)」并连接" : "已导入订阅「\(profile.name)」并设为当前（连接未启动，请查看提示）")
        } else if started {
          CoreStore.shared.logEvent("已更新订阅「\(profile.name)」并重连 · \(stamp)")
        } else {
          CoreStore.shared.logEvent("已更新订阅「\(profile.name)」 · \(stamp)")
        }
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
    if !silent { errorMessage = nil }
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
          return
        }
        try acceptLogin(base: base, result: dictionary)
        password = ""
        captchaCode = ""
        await finishLogin()
      } catch {
        clearPendingAuth()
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
    let base = pendingBase ?? baseUrl
    busy = true
    errorMessage = nil
    Task {
      defer { busy = false }
      do {
        let result = try await publicRequest(base: base, path: "/api/auth/2fa/login", body: ["challenge_token": challenge, "code": code])
        guard let dictionary = result as? [String: Any] else { throw FlybitAccountError(message: "两步验证响应格式无效") }
        // 先校验登录响应并保存内存令牌，成功后才清掉两步验证挑战；失败时保留挑战让用户重试。
        try acceptLogin(base: base, result: dictionary)
        twoFactorChallenge = nil
        twoFactorCode = ""
        password = ""
        captchaCode = ""
        await finishLogin()
      } catch {
        clearPendingAuth()
        errorMessage = Self.message(error)
      }
    }
  }

  func cancelTwoFactor() {
    twoFactorChallenge = nil
    twoFactorCode = ""
    errorMessage = nil
  }

  // MARK: - 账号登录：只取订阅链接

  /// 登录成功：保存响应中的访问令牌与账号标识（仅内存），随后按用途取订阅链接并更新订阅。
  private func acceptLogin(base: String, result: [String: Any]) throws {
    guard let access = result["access_token"] as? String, !access.isEmpty else {
      throw FlybitAccountError(message: "登录响应缺少访问令牌")
    }
    let user = result["user"] as? [String: Any] ?? [:]
    guard let accountID = Self.accountID(from: user, accessToken: access) else {
      throw FlybitAccountError(message: "该站点未返回账号标识，无法绑定账号；请改用订阅链接导入")
    }
    let typed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    let display = Self.displayName(from: user) ?? (typed.isEmpty ? nil : typed)
    pendingToken = access
    pendingBase = base
    pendingBinding = AccountBinding(key: base + "#" + accountID, name: display, site: base)
    pendingAccount = typed.isEmpty ? nil : typed
    pendingPassword = password.isEmpty ? nil : password
  }

  private func clearPendingAuth() {
    pendingToken = nil
    pendingBase = nil
    pendingBinding = nil
    pendingAccount = nil
    pendingPassword = nil
  }

  private func finishLogin() async {
    do {
      let outcome = try await performAccountAction()
      errorMessage = nil
      // 登录/导入结果在弹窗内可见，只记日志不再弹系统通知。
      CoreStore.shared.logEvent(outcome.message)
      completedProfileName = outcome.name
      offerKeychainSaveIfNeeded()
    } catch {
      errorMessage = "登录成功，但\(Self.message(error))"
    }
    clearPendingAuth()
  }

  /// 登录成功后询问是否把账号密码保存进登录钥匙串，供下次触控 ID 一键填入。
  /// 只保存登录凭据，不保存令牌/会话；已在钥匙串里的账号静默更新为本次输入的密码，不再重复询问。
  private func offerKeychainSaveIfNeeded() {
    guard let account = pendingAccount, !account.isEmpty,
          let secret = pendingPassword, !secret.isEmpty, !baseUrl.isEmpty else { return }
    let known = FlybitKeychain.accounts()
    let alreadySaved = known.contains(account)
    if !alreadySaved {
      let alert = NSAlert()
      alert.messageText = "将账号密码保存到登录钥匙串？"
      alert.informativeText = "下次登录时可经触控 ID 或系统密码验证后自动填入。只保存登录凭据，不会保存登录令牌或会话。"
      alert.addButton(withTitle: "保存")
      alert.addButton(withTitle: "不保存")
      guard alert.runModal() == .alertFirstButtonReturn else { return }
    }
    guard FlybitKeychain.savePassword(account: account, password: secret) else {
      CoreStore.shared.notify(.keychainSaveFailed, "保存登录凭据到钥匙串失败")
      return
    }
    FlybitKeychain.deleteLegacyPlaceholderCredential()
    if !alreadySaved { CoreStore.shared.logEvent("已保存登录凭据到登录钥匙串，下次登录可一键填入") }
    loadKeychainAccounts()
  }

  /// 按用途取订阅链接：先校验绑定（重新获取/重置获取），需要重置时调服务器重置接口，再读账号当前订阅链接并写入订阅。
  private func performAccountAction() async throws -> (name: String, message: String) {
    guard let token = pendingToken, let base = pendingBase, let binding = pendingBinding else {
      throw FlybitAccountError(message: "登录信息已失效，请重新登录")
    }
    let store = CoreStore.shared
    guard !store.autoUpdateRunning else { throw FlybitAccountError(message: "正在后台更新订阅，请稍后重试") }
    var targetProfile: NativeStoredProfile?
    if purpose != .add {
      guard let id = targetProfileId, let target = store.profiles.first(where: { $0.id == id }) else {
        throw FlybitAccountError(message: "要更新的订阅已不存在")
      }
      if let boundKey = target.accountKey, !boundKey.isEmpty, boundKey != binding.key {
        let boundName = Self.accountLabel(name: target.accountName, key: boundKey)
        throw FlybitAccountError(message: "无法更新订阅「\(target.name)」：它绑定的是账号「\(boundName)」，当前登录的是账号「\(binding.label)」，已取消操作")
      }
      targetProfile = target
    }
    if purpose == .reset {
      // 服务器没有重置接口文档，按面板实际请求：POST /api/user/reset-subscription，空 JSON 请求体，Bearer 访问令牌。
      _ = try await apiRequest(base: base, path: "/api/user/reset-subscription", method: "POST", body: [:], token: token)
    }
    let account = try await apiRequest(base: base, path: "/api/user/account", token: token)
    guard let dictionary = account as? [String: Any] else { throw FlybitAccountError(message: "账户响应格式无效") }
    guard let raw = dictionary["subscription_url"] as? String, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw FlybitAccountError(message: "账户没有返回订阅地址，请联系站点确认套餐状态")
    }
    guard let subscription = Self.withClashFormat(raw) else {
      throw FlybitAccountError(message: "账户返回的订阅地址格式无效")
    }
    let siteName = (dictionary["site_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    switch purpose {
    case .add:
      let typedName = accountName.trimmingCharacters(in: .whitespacesAndNewlines)
      let suggested = typedName.isEmpty ? siteName : typedName
      let result = try await store.importSubscription(urlString: subscription.absoluteString, suggestedName: suggested, kind: "fboard", account: binding, nameIsUserChosen: !typedName.isEmpty)
      let profile = result.profile
      if result.keptExistingBinding {
        // 同链接已属于另一个已绑定账号：保留先绑定的账号，不改绑、不新增，只同步了配置；
        // 若这条订阅正在运行，需要按刚同步的新配置重连，否则内核仍跑旧配置而订阅 revision 已变化。
        let restarted = await store.reconnectIfRunning(profile.id)
        let suffix = restarted ? "，并按新配置重连" : ""
        return (profile.name, "此订阅链接已存在于「\(profile.name)」并绑定账号 \(Self.bindingLabel(profile))，无法新增，已同步该订阅\(suffix)")
      }
      let started = await store.applyImportedProfile(profile.id)
      let action = result.created ? "已添加账号订阅" : "已更新账号订阅"
      let message = started ? "\(action)「\(profile.name)」并已连接" : "\(action)「\(profile.name)」并设为当前（连接未启动，请查看提示）"
      return (profile.name, message)
    case .refetch, .reset:
      guard let targetProfile else { throw FlybitAccountError(message: "要更新的订阅已不存在") }
      let result = try await store.importSubscription(urlString: subscription.absoluteString, suggestedName: nil, kind: "fboard", activate: false, targetProfileId: targetProfile.id, account: binding)
      let restarted = await store.reconnectIfRunning(result.profile.id)
      let action = purpose == .reset ? "已重置订阅链接" : "已重新获取订阅链接"
      let message = restarted ? "\(action)「\(result.profile.name)」并按新链接重连" : "\(action)「\(result.profile.name)」并更新配置"
      return (result.profile.name, message)
    }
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

  /// 账号唯一标识（不可修改）：优先取登录响应 user.id（或 user_id / uid）；响应里没有时退回到访问令牌载荷里的 user_id / sub。
  private static func accountID(from user: [String: Any], accessToken: String) -> String? {
    for key in ["id", "user_id", "uid"] {
      if let value = user[key] {
        if let text = value as? String, !text.isEmpty { return text }
        if let number = value as? NSNumber { return number.stringValue }
      }
    }
    let parts = accessToken.split(separator: ".")
    if parts.count >= 2, let data = base64URLDecode(String(parts[1])),
       let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      for key in ["user_id", "sub"] {
        if let value = payload[key] {
          if let text = value as? String, !text.isEmpty { return text }
          if let number = value as? NSNumber { return number.stringValue }
        }
      }
    }
    return nil
  }

  private static func base64URLDecode(_ raw: String) -> Data? {
    var text = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while text.count % 4 != 0 { text += "=" }
    return Data(base64Encoded: text)
  }

  /// 账号显示名（用户名/邮箱/昵称），仅用于展示。
  private static func displayName(from user: [String: Any]) -> String? {
    for key in ["username", "name", "email", "nickname"] {
      if let value = user[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return value }
    }
    return nil
  }

  private static func accountLabel(name: String?, key: String) -> String {
    if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
    return key.components(separatedBy: "#").last ?? key
  }

  private static func bindingLabel(_ profile: NativeStoredProfile) -> String {
    accountLabel(name: profile.accountName, key: profile.accountKey ?? "")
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

private enum LoginField: Hashable {
  case identifier
  case password
}

struct SubscriptionImportCard: View {
  @EnvironmentObject private var store: CoreStore
  @StateObject private var model: FlybitAccountModel
  @FocusState private var focusedLoginField: LoginField?
  var onImported: ((String) -> Void)?

  init(initialMode: ImportMode = .link, purpose: AccountLinkPurpose = .add, targetProfileId: String? = nil, initialSite: String? = nil, onImported: ((String) -> Void)? = nil) {
    _model = StateObject(wrappedValue: FlybitAccountModel(initialMode: initialMode, purpose: purpose, targetProfileId: targetProfileId, initialSite: initialSite))
    self.onImported = onImported
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        NodexSectionTitle("导入与连接")
        Spacer()
        ImportModeCapsule(selected: model.mode, enabled: !model.busy && !model.keychainBusy) { next in
          if model.mode != next { model.mode = next }
        }
      }
      if let hint = model.purposeHint, model.mode == .flybit {
        Text(hint).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
      }
      if let error = model.errorMessage {
        NodexNotice(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange)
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
    .onAppear {
      // 直接以 Flybit 账号登录页打开时也要准备验证码/站点信息。
      if model.mode == .flybit { model.prepareWhenSelected() }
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
      guard data.count <= 20 * 1024 * 1024 else { store.notify(.accountFileError, "配置文件过大（超过 20MB），已取消导入"); return }
      guard let text = String(data: data, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        store.notify(.accountFileError, "无法读取配置文件：内容为空或不是 UTF-8 文本")
        return
      }
      let name = url.deletingPathExtension().lastPathComponent
      store.addLocalConfig(name: name, config: text)
      onImported?(name)
    } catch {
      store.notify(.accountFileError, "读取本地配置文件失败：\(error.localizedDescription)")
    }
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
    if model.twoFactorChallenge != nil {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          Image(systemName: "key.horizontal.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor)
          Text("两步验证").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        }
        VStack(alignment: .leading, spacing: 5) {
          fieldLabel("验证码")
          TextField("验证器中的 6 位验证码", text: $model.twoFactorCode)
            .textFieldStyle(.roundedBorder)
            .disabled(model.busy)
        }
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
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          Image(systemName: "person.crop.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor)
          Text("Flybit 账号").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          Text(URL(string: model.baseUrl)?.host ?? "flybit").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.66))
            .lineLimit(1)
          if model.busy && model.captchaImageData == nil { ProgressView().controlSize(.small) }
          Spacer(minLength: 0)
        }
        if model.purpose == .add {
          VStack(alignment: .leading, spacing: 5) {
            fieldLabel("订阅名称（可选）")
            TextField("留空使用站点名，之后可在订阅里修改", text: $model.accountName)
              .textFieldStyle(.roundedBorder)
              .disabled(model.busy || model.keychainBusy)
            Text("名称只用于在订阅列表中显示，不会改变 Flybit 账号。")
              .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.62))
          }
        }
        HStack(alignment: .top, spacing: 10) {
          VStack(alignment: .leading, spacing: 5) {
            fieldLabel("用户名或邮箱")
            TextField("输入 Flybit 登录账号", text: $model.identifier)
              .textFieldStyle(.roundedBorder)
              .textContentType(.username)
              .focused($focusedLoginField, equals: .identifier)
          }
          VStack(alignment: .leading, spacing: 5) {
            fieldLabel("密码")
            SecureField("输入登录密码", text: $model.password)
              .textFieldStyle(.roundedBorder)
              .textContentType(.password)
              .focused($focusedLoginField, equals: .password)
          }
        }
        .disabled(model.busy || model.keychainBusy)
        // 点击账号或密码输入框时，像网页自动填充那样在下方弹出钥匙串建议；只读取系统钥匙串，不写入。
        if focusedLoginField != nil, !model.keychainAccounts.isEmpty {
          HStack(spacing: 8) {
            Image(systemName: "touchid").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor)
            Text(model.keychainAccounts.count == 1 ? "钥匙串一键填入" : "钥匙串账号")
              .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.78))
            ForEach(model.keychainAccounts, id: \.self) { account in
              Button {
                model.fillFromKeychainWithBiometrics(account)
              } label: {
                Text(account)
              }
              .buttonStyle(.bordered).controlSize(.small)
              .disabled(model.busy || model.keychainBusy)
            }
            if model.keychainBusy { ProgressView().controlSize(.mini) }
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 8).padding(.vertical, 6)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.045)))
        }
        if model.captchaRequired {
          VStack(alignment: .leading, spacing: 5) {
            fieldLabel("图形验证码")
            HStack(alignment: .center, spacing: 10) {
              if let data = model.captchaImageData, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit().frame(height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
              }
              TextField("输入图片中的验证码", text: $model.captchaCode)
                .textFieldStyle(.roundedBorder)
                .disabled(model.busy)
            }
          }
        }
        Text(loginFootnote)
          .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 10) {
          Button(model.busy ? "正在登录…" : loginButtonTitle) { model.login() }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy || model.keychainBusy || model.identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.password.isEmpty)
          Button(model.captchaRequired ? "换一张" : "获取验证码") { model.loadCaptcha() }
            .buttonStyle(.bordered)
            .disabled(model.busy || model.baseUrl.isEmpty)
          if model.busy { ProgressView().controlSize(.small) }
          Spacer()
        }
      }
      .onAppear { model.loadKeychainAccounts() }
      .onChange(of: focusedLoginField) { _, field in
        if field != nil { model.loadKeychainAccounts() }
      }
    }
  }

  private func fieldLabel(_ text: String) -> some View {
    Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
  }

  private var loginButtonTitle: String {
    switch model.purpose {
    case .add: return "登录 Flybit 账号"
    case .refetch: return "登录并获取订阅链接"
    case .reset: return "登录并重置订阅链接"
    }
  }

  private var loginFootnote: String {
    switch model.purpose {
    case .add: return "登录只用于获取订阅链接：不会保存登录状态，之后刷新与自动更新直接按订阅里保存的链接同步。"
    case .refetch: return "登录只用于取账号当前订阅链接：不会保存登录状态。"
    case .reset: return "登录只用于重置并获取订阅链接：不会保存登录状态。"
    }
  }
}
