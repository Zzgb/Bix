import AppKit
import Combine
import Foundation
import UserNotifications

/// GitHub 最新 Release 检查：只读公共 API，不上传任何本机信息。
/// 支持手动检查与默认 24 小时自动检查（可在设置中关闭）。
@MainActor
final class UpdateChecker: ObservableObject {
  static let shared = UpdateChecker()
  static let intervalOptions = [6, 12, 24, 48]

  /// 复制给用户的更新命令：必须先刷新 tap，否则 brew 看不到新版本。
  static let brewUpdateCommand = "brew update && brew upgrade --cask bix"

  @Published private(set) var checking = false
  @Published private(set) var status: String?
  @Published private(set) var releaseURL: URL?
  @Published private(set) var latestTag: String?
  @Published private(set) var updateAvailable = false
  @Published private(set) var copiedBrewCommand = false
  /// 安装方式：Homebrew 管理的只提示 brew 命令，手动安装的提示下载 DMG。
  let installMethod: BixInstallMethod
  @Published var autoCheckEnabled: Bool {
    didSet {
      UserDefaults.standard.set(autoCheckEnabled, forKey: Self.autoKey)
      if autoCheckEnabled && !oldValue { autoCheckIfDue() }
    }
  }
  @Published var intervalHours: Int {
    didSet { UserDefaults.standard.set(intervalHours, forKey: Self.intervalKey) }
  }

  private static let autoKey = "io.github.zzgb.bix.update.auto-check"
  private static let intervalKey = "io.github.zzgb.bix.update.interval-hours"
  private static let lastCheckKey = "io.github.zzgb.bix.update.last-check"
  private let repository = "Zzgb/Bix"
  private var timer: Timer?

  private init() {
    let defaults = UserDefaults.standard
    autoCheckEnabled = defaults.object(forKey: Self.autoKey) == nil ? true : defaults.bool(forKey: Self.autoKey)
    let savedInterval = defaults.integer(forKey: Self.intervalKey)
    intervalHours = Self.intervalOptions.contains(savedInterval) ? savedInterval : 24
    installMethod = BixInstallMethod.detect()
  }

  func copyBrewUpdateCommand() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(Self.brewUpdateCommand, forType: .string)
    copiedBrewCommand = true
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 1_600_000_000)
      self?.copiedBrewCommand = false
    }
  }

  /// App 启动后调用：启动时若已到期则延迟 10 秒检查，之后每 15 分钟判断一次是否达到设定间隔。
  func startAutoCheck() {
    guard timer == nil else { return }
    let timer = Timer(timeInterval: 900, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in self?.autoCheckIfDue() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 10_000_000_000)
      self?.autoCheckIfDue()
    }
  }

  private func autoCheckIfDue() {
    guard autoCheckEnabled, !checking else { return }
    if let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date,
       Date().timeIntervalSince(last) < Double(intervalHours) * 3600 {
      return
    }
    check(manual: false)
  }

  func check(manual: Bool = true) {
    guard !checking else { return }
    checking = true
    status = nil
    releaseURL = nil
    latestTag = nil
    updateAvailable = false
    Task {
      defer { checking = false }
      do {
        // 使用公开的 Releases Atom feed，不走匿名 GitHub API，避免代理共享出口 IP 触发 60 次/小时限流。
        guard let url = URL(string: "https://github.com/\(repository)/releases.atom") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/atom+xml, application/xml;q=0.9, */*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("Bix-macOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
          status = "检查更新失败：GitHub 返回 \(((response as? HTTPURLResponse)?.statusCode) ?? 0)"
          return
        }
        UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
        let parser = ReleasesAtomParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        _ = xml.parse()
        guard let tag = parser.tag, !tag.isEmpty else {
          let text = String(data: data, encoding: .utf8) ?? ""
          status = text.contains("<entry>") ? "检查更新失败：发布源格式无效" : "GitHub 暂未发布任何版本"
          return
        }
        latestTag = tag
        releaseURL = parser.link ?? URL(string: "https://github.com/\(repository)/releases/tag/\(tag)")
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let comparison = Self.compare(tag, current)
        if comparison > 0 {
          status = "发现新版本 \(tag)（当前 \(current)）"
          updateAvailable = true
          await postUpdateNotification(tag: tag)
        } else if comparison == 0 {
          status = "当前已是最新版本 \(tag)"
        } else {
          status = "当前版本 \(current) 新于 GitHub 最新发布 \(tag)"
        }
      } catch {
        status = "检查更新失败：\(error.localizedDescription)"
      }
    }
  }

  private static let lastNotifiedTagKey = "io.github.zzgb.bix.update.last-notified-tag"

  /// 发现新版本时发一条系统通知，不弹窗打断；同一版本只通知一次。
  private func postUpdateNotification(tag: String) async {
    let defaults = UserDefaults.standard
    guard defaults.string(forKey: Self.lastNotifiedTagKey) != tag else { return }
    let center = UNUserNotificationCenter.current()
    let status = await center.notificationSettings().authorizationStatus
    var granted = status == .authorized || status == .provisional
    if status == .notDetermined {
      granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }
    guard granted else { return }
    let content = UNMutableNotificationContent()
    content.title = "Bix 有新版本 \(tag)"
    content.body = installMethod == .homebrew
      ? "在终端运行 \(Self.brewUpdateCommand) 即可更新"
      : "打开「设置 → 关于」前往发布页下载"
    content.sound = .default
    try? await center.add(UNNotificationRequest(identifier: "update-\(tag)", content: content, trigger: nil))
    defaults.set(tag, forKey: Self.lastNotifiedTagKey)
  }

  /// 返回 latest 相对 current 的比较：>0 表示有更新，==0 相同，<0 当前更新；无法解析时按字符串相等回退。
  private static func compare(_ latest: String, _ current: String) -> Int {
    let lhs = versionParts(latest)
    let rhs = versionParts(current)
    guard !lhs.isEmpty, !rhs.isEmpty else {
      return latest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == current.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ? 0 : -1
    }
    let count = max(lhs.count, rhs.count)
    for index in 0..<count {
      let a = index < lhs.count ? lhs[index] : 0
      let b = index < rhs.count ? rhs[index] : 0
      if a != b { return a > b ? 1 : -1 }
    }
    return 0
  }

  private static func versionParts(_ raw: String) -> [Int] {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let digits = trimmed.drop { $0 == "v" || $0 == "V" }.prefix { $0.isNumber || $0 == "." }
    guard !digits.isEmpty else { return [] }
    let parts = digits.split(separator: ".", omittingEmptySubsequences: true)
    guard !parts.isEmpty, parts.allSatisfy({ Int($0) != nil }) else { return [] }
    return parts.compactMap { Int($0) }
  }
}


/// 安装方式识别：Homebrew 会把应用放在 Caskroom/bix/<版本>/ 下，或移动到 /Applications 后在
/// Caskroom 留软链指向它；两种布局都按 Homebrew 管理处理，其余视为手动安装。
enum BixInstallMethod {
  case homebrew
  case manual

  static func detect(bundleURL: URL = Bundle.main.bundleURL) -> BixInstallMethod {
    let files = FileManager.default
    let resolved = bundleURL.resolvingSymlinksInPath().path
    if resolved.contains("/Caskroom/bix/") { return .homebrew }
    for prefix in ["/opt/homebrew", "/usr/local"] {
      let caskroom = URL(fileURLWithPath: prefix + "/Caskroom/bix")
      guard let versions = try? files.contentsOfDirectory(at: caskroom, includingPropertiesForKeys: nil) else { continue }
      for version in versions {
        let staged = version.appendingPathComponent("Bix.app")
        guard let link = try? files.destinationOfSymbolicLink(atPath: staged.path) else { continue }
        let target = URL(fileURLWithPath: link, relativeTo: version).resolvingSymlinksInPath().path
        if target == resolved { return .homebrew }
      }
    }
    return .manual
  }
}

/// 解析 GitHub Releases Atom feed 的第一条 release，避免依赖限流的 REST API。
private final class ReleasesAtomParser: NSObject, XMLParserDelegate {
  private(set) var tag: String?
  private(set) var link: URL?
  private var entryCount = 0
  private var inFirstEntry = false
  private var readingID = false
  private var idBuffer = ""

  func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
    if elementName == "entry" {
      entryCount += 1
      if entryCount == 1 {
        inFirstEntry = true
      } else {
        parser.abortParsing()
      }
      return
    }
    guard inFirstEntry else { return }
    if elementName == "id" {
      readingID = true
      idBuffer = ""
    } else if elementName == "link", link == nil, let href = attributeDict["href"] {
      link = URL(string: href)
    }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    if inFirstEntry, readingID { idBuffer += string }
  }

  func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
    if elementName == "id", inFirstEntry, readingID {
      let id = idBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
      if let slash = id.lastIndex(of: "/") {
        let raw = String(id[id.index(after: slash)...])
        tag = raw.removingPercentEncoding ?? raw
      }
      readingID = false
    }
    if elementName == "entry" { inFirstEntry = false }
  }
}
