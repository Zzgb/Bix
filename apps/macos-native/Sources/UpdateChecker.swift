import AppKit
import Combine
import Foundation

/// GitHub 最新 Release 检查：只读公共 API，不上传任何本机信息。
@MainActor
final class UpdateChecker: ObservableObject {
  @Published private(set) var checking = false
  @Published private(set) var status: String?
  @Published private(set) var releaseURL: URL?
  @Published private(set) var latestTag: String?

  private let repository = "Zzgb/NodeX"

  func check() {
    guard !checking else { return }
    checking = true
    status = nil
    releaseURL = nil
    latestTag = nil
    Task {
      defer { checking = false }
      do {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=1") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Bix-macOS", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
          status = "检查更新失败：GitHub 返回 \(((response as? HTTPURLResponse)?.statusCode) ?? 0)"
          return
        }
        guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
          status = "检查更新失败：响应格式无效"
          return
        }
        guard let latest = list.first, let tag = latest["tag_name"] as? String, !tag.isEmpty else {
          status = "GitHub 暂未发布任何版本"
          return
        }
        latestTag = tag
        if let html = latest["html_url"] as? String { releaseURL = URL(string: html) }
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let comparison = Self.compare(tag, current)
        if comparison > 0 {
          status = "发现新版本 \(tag)（当前 \(current)）"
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
