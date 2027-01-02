import Combine
import Foundation
import SwiftUI

/// 日志排序方式：默认按时间倒序（最新在前），也可切换为时间正序（最早在前）。
private enum LogsSortOrder: String, CaseIterable, Identifiable {
  case newest
  case oldest

  var id: String { rawValue }
  var title: String {
    switch self {
    case .newest: return "时间倒序"
    case .oldest: return "时间正序"
    }
  }
}

@MainActor
private final class LogsViewModel: ObservableObject {
  @Published var filter: String = "all" { didSet { page = 0; rebuildVisible() } }
  @Published var sortOrder: LogsSortOrder = .newest { didSet { page = 0; rebuildVisible() } }
  @Published var page: Int = 0
  @Published private(set) var logs: [NativeLogRecord] = []
  /// 已按级别过滤并按 id 排好序的可见行：只在日志、筛选或排序变化时重算，视图直接读取。
  @Published private(set) var visible: [NativeLogRecord] = []
  @Published private(set) var logsError: String?
  @Published private(set) var isInteractive = false
  private var maxID: UInt64 = 0
  private let store: CoreStore
  private var cancellables = Set<AnyCancellable>()

  init(store: CoreStore) {
    self.store = store
    // 日志不再走 store.$logs 快照（全量替换导致整页重绘），此处只订阅交互态。
    Publishers.CombineLatest(store.$isMainWindowVisible, store.$isMenuPanelOpen)
      .map { $0 || $1 }
      .removeDuplicates()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in self?.isInteractive = value }
      .store(in: &cancellables)
    // 设置页清空运行日志后，内核 id 继续递增，增量游标察觉不到，必须由广播丢弃缓存。
    NotificationCenter.default.publisher(for: .nodexLogsCleared)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.clearCache() }
      .store(in: &cancellables)
  }

  /// 离开日志页时清空缓存：下次进入重新探测内核尾部即可，不常驻内存。
  func clearCache() {
    logs = []
    visible = []
    maxID = 0
    logsError = nil
  }

  /// 增量拉取：只取 after 之后的新行追加进缓存，避免每轮全量重取与重解码。
  func refreshLogs() async {
    do {
      var payload: [String: Any] = ["pageSize": 128, "after": maxID]
      if maxID == 0 {
        let probe = try await fetchPage(["pageSize": 1])
        let through = probe.through ?? 0
        guard through > 0 else { clearCache(); return }
        // 首次进入取最近尾部（最多 128 条），后续轮询靠游标只拿新增。
        payload = ["pageSize": 128, "after": through > 128 ? through - 128 : 0]
      }
      for _ in 0..<8 {
        let page = try await fetchPage(payload)
        let through = page.through ?? 0
        let rows = page.rows ?? []
        if maxID > 0, through < maxID {
          // 清空或内核重启后 id 重新计数，旧缓存整体失效，按本页结果重建。
          replaceCache(with: rows)
          logsError = nil
          return
        }
        appendNew(rows)
        guard page.more == true, let last = logs.last?.id, last > 0 else { break }
        payload = ["pageSize": 128, "after": last]
      }
      logsError = nil
    } catch {
      logsError = error.localizedDescription
    }
  }

  private func fetchPage(_ payload: [String: Any]) async throws -> NativeLogPage {
    let raw = try await NodexVPNController.shared.request("logs.get", payload)
    guard let dict = raw as? [String: Any] else { return NativeLogPage() }
    let data = try JSONSerialization.data(withJSONObject: dict)
    return try JSONDecoder().decode(NativeLogPage.self, from: data)
  }

  private func appendNew(_ rows: [NativeLogRecord]) {
    let fresh = rows.filter { ($0.id ?? 0) > maxID }.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
    guard !fresh.isEmpty else { return }
    logs.append(contentsOf: fresh)
    if let last = fresh.last?.id { maxID = max(maxID, last) }
    // 缓存只服务于本页展示，超出上限丢弃最旧，避免长时间运行内存无限增长。
    if logs.count > 512 { logs.removeFirst(logs.count - 512) }
    rebuildVisible()
  }

  private func replaceCache(with rows: [NativeLogRecord]) {
    logs = rows.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
    maxID = logs.last?.id ?? 0
    rebuildVisible()
  }

  /// 级别过滤与排序只在这里做一次：id 即写入顺序，无需解析时间戳。
  private func rebuildVisible() {
    let matched = logs.filter { record in
      let level = (record.level ?? "info").lowercased()
      switch filter {
      case "error": return level == "error"
      case "warning": return level == "warning" || level == "warn"
      case "info": return level == "info" || level == "debug"
      default: return true
      }
    }
    let ordered = matched.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
    visible = sortOrder == .newest ? Array(ordered.reversed()) : ordered
  }
}

private extension NativeLogRecord {
  /// 内核每条日志的自增 id，直接作为 SwiftUI 稳定标识，避免 offset 引发整页重绘。
  var stableID: String { String(id ?? 0) }
}

/// 运行日志区块（嵌入「日志与统计」页）：实时读取内核日志，支持级别过滤、写入设置与清空。
struct LogsContent: View {
  private let store: CoreStore
  @StateObject private var model: LogsViewModel
  private let pageSize = 20

  init(store: CoreStore) {
    self.store = store
    _model = StateObject(wrappedValue: LogsViewModel(store: store))
  }

  private var pageCount: Int { max(1, Int(ceil(Double(model.visible.count) / Double(pageSize)))) }
  private var safePage: Int { min(max(model.page, 0), pageCount - 1) }
  private var pagedLogs: [NativeLogRecord] {
    let start = safePage * pageSize
    return Array(model.visible.dropFirst(start).prefix(pageSize))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      notices
      toolbar
      if model.visible.isEmpty {
        NodexNotice(symbol: "doc.text", text: model.logs.isEmpty ? "暂无日志。" : "当前筛选条件下没有日志。", tint: .secondary)
      } else {
        logList
      }
    }
    .onDisappear { model.clearCache() }
    .onChange(of: model.visible.count) { _, _ in if model.page >= pageCount { model.page = max(0, pageCount - 1) } }
    .task(id: model.isInteractive) {
      guard model.isInteractive else { return }
      while !Task.isCancelled, model.isInteractive {
        await model.refreshLogs()
        do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { break }
      }
    }
  }

  @ViewBuilder private var notices: some View {
    if let error = model.logsError {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "读取日志失败：\(error)", tint: .orange)
    }
  }

  private var toolbar: some View {
    HStack(spacing: 12) {
      Picker("级别", selection: $model.filter) {
        Text("全部").tag("all")
        Text("信息").tag("info")
        Text("警告").tag("warning")
        Text("错误").tag("error")
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 320)
      Picker("排序", selection: $model.sortOrder) {
        ForEach(LogsSortOrder.allCases) { order in
          Text(order.title).tag(order)
        }
      }
      .pickerStyle(.menu)
      .fixedSize()
      Text("共 \(model.visible.count) 条可见 · 每页 \(pageSize) 条 · 每 2 秒自动刷新")
        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.74))
      Spacer()
      Button("刷新") { Task { await model.refreshLogs() } }.buttonStyle(.bordered).controlSize(.small)
      Button("查看本地文件") { store.openCoreLogFile() }.buttonStyle(.bordered).controlSize(.small)
    }
  }

  private var logList: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "doc.text.fill").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.accentColor)
        Text("运行日志（最近 \(model.logs.count) 条）").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.82))
        Spacer()
        Text("每页 \(pageSize) 条").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.62))
      }
      .padding(.horizontal, 14).padding(.vertical, 8)
      .background(NodexTheme.subtleFill)
      Divider().opacity(0.5)
      ForEach(pagedLogs, id: \.stableID) { record in
        LogRow(record: record)
        if record.stableID != pagedLogs.last?.stableID { Divider().opacity(0.4).padding(.horizontal, 14) }
      }
      if pageCount > 1 {
        Divider().opacity(0.5)
        HStack(spacing: 10) {
          let start = safePage * pageSize + 1
          let end = min(model.visible.count, start + pageSize - 1)
          Text("第 \(start)–\(end) 条，共 \(model.visible.count) 条").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.76)).monospacedDigit()
          Spacer()
          Button("上一页") { model.page = max(0, safePage - 1) }
            .buttonStyle(.bordered).controlSize(.small).disabled(safePage <= 0)
          Text("第 \(safePage + 1) / \(pageCount) 页").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
          Button("下一页") { model.page = min(pageCount - 1, safePage + 1) }
            .buttonStyle(.bordered).controlSize(.small).disabled(safePage >= pageCount - 1)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(NodexTheme.subtleFill.opacity(0.7))
      }
    }
    .background(RoundedRectangle(cornerRadius: NodexTheme.cardRadius, style: .continuous).fill(NodexTheme.cardBackground))
    .clipShape(RoundedRectangle(cornerRadius: NodexTheme.cardRadius, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: NodexTheme.cardRadius, style: .continuous).strokeBorder(NodexTheme.cardBorder, lineWidth: 1.4))
    .shadow(color: Color.black.opacity(0.07), radius: 8, x: 0, y: 2)
  }
}

private struct LogDisplay {
  let title: String
  let details: [String]
  let structured: Bool
  let failed: Bool

  init(message: String) {
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if let parsed = Self.parseDial(text) {
      title = parsed.title
      details = parsed.details
      structured = true
      failed = parsed.failed
      return
    }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    title = lines.first ?? ""
    details = lines.dropFirst().filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    structured = false
    failed = text.localizedCaseInsensitiveContains("error") || text.localizedCaseInsensitiveContains("failed") || text.contains("失败") || text.contains("超时") || text.contains("error:")
  }

  private static let dialRegex = try! NSRegularExpression(
    pattern: #"^\[(TCP|UDP)\]\s+dial\s+(.+?)\s+\(match\s+([^)]+)\)\s+(.+?)\s+-->\s+([^\s]+)(?:\s+error:\s*([\s\S]+))?$"#
  )

  private static func parseDial(_ text: String) -> (title: String, details: [String], failed: Bool)? {
    guard let match = Self.dialRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          match.numberOfRanges >= 6 else { return nil }
    func group(_ index: Int) -> String {
      guard index < match.numberOfRanges, let range = Range(match.range(at: index), in: text) else { return "" }
      return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let proto = group(1)
    let target = group(2)
    let rule = group(3)
    let source = group(4)
    let destination = group(5)
    let errorText = match.numberOfRanges > 6 ? group(6) : ""
    let failed = !errorText.isEmpty
    let title = "\(proto) \(failed ? "连接失败" : "连接") → \(destination)"
    var details = ["策略：\(target)  ·  命中规则：\(rule)"]
    if source != destination { details.append("来源：\(source)") }
    if failed { details.append("错误：\(errorText.replacingOccurrences(of: "\n", with: " "))") }
    return (title, details, failed)
  }
}

private struct LogRow: View {
  let record: NativeLogRecord

  private var display: LogDisplay { LogDisplay(message: record.message ?? "") }
  private var normalizedLevel: String { (record.level ?? "info").lowercased() }

  private var levelLabel: String {
    switch normalizedLevel {
    case "error": return "错误"
    case "warning", "warn": return "警告"
    case "debug": return "调试"
    default: return "信息"
    }
  }

  private var levelColor: Color {
    switch normalizedLevel {
    case "error": return .red
    case "warning", "warn": return .orange
    case "debug": return .secondary
    default: return .accentColor
    }
  }

  private var rowTint: Color {
    switch normalizedLevel {
    case "error": return Color.red.opacity(0.055)
    case "warning", "warn": return Color.orange.opacity(0.045)
    default: return Color.clear
    }
  }

  var body: some View {
    let content = display
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(levelLabel)
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(levelColor)
          .padding(.horizontal, 7).padding(.vertical, 2)
          .background(levelColor.opacity(0.13), in: Capsule())
        Text(Self.timestamp(record.time))
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.primary.opacity(0.62))
          .monospacedDigit()
        if let id = record.id {
          Text("#\(id)")
            .font(.system(size: 10.5))
            .foregroundStyle(.primary.opacity(0.4))
            .monospacedDigit()
        }
        Spacer(minLength: 0)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(content.title.isEmpty ? "（空消息）" : content.title)
          .font(.system(size: 12.5, weight: content.failed ? .medium : .regular))
          .foregroundStyle(.primary)
          .lineSpacing(2)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        ForEach(Array(content.details.enumerated()), id: \.offset) { _, line in
          Text(line)
            .font(.system(size: 11.5))
            .foregroundStyle(.primary.opacity(0.72))
            .lineSpacing(2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .padding(.leading, 13)
    .padding(.trailing, 14)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(rowTint)
    .overlay(alignment: .leading) {
      RoundedRectangle(cornerRadius: 1.5, style: .continuous)
        .fill(normalizedLevel == "info" || normalizedLevel == "debug" ? levelColor.opacity(0.45) : levelColor.opacity(0.9))
        .frame(width: 3)
        .padding(.vertical, 8)
        .padding(.leading, 6)
    }
  }

  private static func timestamp(_ value: String?) -> String {
    nodexLogTimestamp(value)
  }
}
