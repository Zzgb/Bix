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
  @Published var filter: String = "all"
  @Published var sortOrder: LogsSortOrder = .newest
  @Published var page: Int = 0
  @Published private(set) var logs: [NativeLogRecord] = []
  @Published private(set) var logsError: String?
  @Published private(set) var isInteractive = false
  private let store: CoreStore
  private var cancellables = Set<AnyCancellable>()

  init(store: CoreStore) {
    self.store = store
    // 只订阅日志页用到的数据：主轮询每秒更新速率/快照时不再重算整个日志与统计页面。
    store.$logs
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in self?.logs = value }
      .store(in: &cancellables)
    store.$logsError
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in self?.logsError = value }
      .store(in: &cancellables)
    Publishers.CombineLatest(store.$isMainWindowVisible, store.$isMenuPanelOpen)
      .map { $0 || $1 }
      .removeDuplicates()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in self?.isInteractive = value }
      .store(in: &cancellables)
  }
}

/// 运行日志区块（嵌入「日志与统计」页）：实时读取内核日志，支持级别过滤与清空。
struct LogsContent: View {
  private let store: CoreStore
  @StateObject private var model: LogsViewModel
  private let pageSize = 20

  init(store: CoreStore) {
    self.store = store
    _model = StateObject(wrappedValue: LogsViewModel(store: store))
  }

  private var filtered: [NativeLogRecord] {
    let matched = model.logs.filter { record in
      let level = (record.level ?? "info").lowercased()
      switch model.filter {
      case "error": return level == "error"
      case "warning": return level == "warning" || level == "warn"
      case "info": return level == "info" || level == "debug"
      default: return true
      }
    }
    return matched.enumerated().sorted { lhs, rhs in
      let order = Self.compareLogTime(lhs.element, rhs.element)
      if order != 0 {
        return model.sortOrder == .newest ? order > 0 : order < 0
      }
      // 时间相同（或都无法解析）时按日志序号排，再相同则保持内核返回的先后顺序。
      let leftID = lhs.element.id ?? 0
      let rightID = rhs.element.id ?? 0
      if leftID != rightID {
        return model.sortOrder == .newest ? leftID > rightID : leftID < rightID
      }
      return lhs.offset < rhs.offset
    }.map(\.element)
  }

  /// 比较两条日志的时间：优先解析 RFC3339 时间戳，解析失败时退回字符串比较。
  private static func compareLogTime(_ lhs: NativeLogRecord, _ rhs: NativeLogRecord) -> Int {
    let leftDate = Self.parseLogDate(lhs.time)
    let rightDate = Self.parseLogDate(rhs.time)
    if let leftDate, let rightDate {
      if leftDate == rightDate { return 0 }
      return leftDate < rightDate ? -1 : 1
    }
    let leftText = lhs.time ?? ""
    let rightText = rhs.time ?? ""
    if leftText == rightText { return 0 }
    return leftText < rightText ? -1 : 1
  }

  private static let isoWithFraction: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  private static let isoWithoutFraction: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()

  private static func parseLogDate(_ value: String?) -> Date? {
    guard let value, !value.isEmpty else { return nil }
    if let date = Self.isoWithFraction.date(from: value) { return date }
    return Self.isoWithoutFraction.date(from: value)
  }

  private var pageCount: Int { max(1, Int(ceil(Double(filtered.count) / Double(pageSize)))) }
  private var safePage: Int { min(max(model.page, 0), pageCount - 1) }
  private var pagedLogs: [NativeLogRecord] {
    let start = safePage * pageSize
    return Array(filtered.dropFirst(start).prefix(pageSize))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      notices
      toolbar
      if filtered.isEmpty {
        NodexNotice(symbol: "doc.text", text: model.logs.isEmpty ? "暂无日志。" : "当前筛选条件下没有日志。", tint: .secondary)
      } else {
        logList
      }
    }
    .onDisappear { store.clearLogsCache() }
    .onChange(of: model.filter) { _, _ in model.page = 0 }
    .onChange(of: model.sortOrder) { _, _ in model.page = 0 }
    .onChange(of: filtered.count) { _, _ in if model.page >= pageCount { model.page = max(0, pageCount - 1) } }
    .task(id: model.isInteractive) {
      guard model.isInteractive else { return }
      while !Task.isCancelled, model.isInteractive {
        await store.refreshLogs()
        do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { break }
      }
    }
  }

  @ViewBuilder private var notices: some View {
    if let error = store.logsError {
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
      Text("共 \(filtered.count) 条可见 · 每页 \(pageSize) 条 · 每 2 秒自动刷新")
        .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.74))
      Spacer()
      Button("刷新") { Task { await store.refreshLogs() } }.buttonStyle(.bordered).controlSize(.small)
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
      ForEach(Array(pagedLogs.enumerated()), id: \.offset) { _, record in
        LogRow(record: record)
        if record.id != pagedLogs.last?.id { Divider().opacity(0.4).padding(.horizontal, 14) }
      }
      if pageCount > 1 {
        Divider().opacity(0.5)
        HStack(spacing: 10) {
          let start = safePage * pageSize + 1
          let end = min(filtered.count, start + pageSize - 1)
          Text("第 \(start)–\(end) 条，共 \(filtered.count) 条").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.76)).monospacedDigit()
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

