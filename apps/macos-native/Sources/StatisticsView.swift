import AppKit
import Combine
import Foundation
import SwiftUI

struct StatisticsProfileOption: Identifiable, Equatable {
  let id: String
  let name: String
  let archived: Bool
}

@MainActor
private final class StatisticsViewModel: ObservableObject {
  @Published var days: Int = 7
  @Published var selectedProfileId: String?
  @Published var hoveredDateKey: String?
  /// 热力图显示的序列：both / download / upload。
  @Published var seriesFilter: String = "both"
  /// 目标域名排行当前页（内核 1 基、每页 10 条）。
  @Published var rankingPage: Int = 1
  @Published private(set) var statistics: NativeTrafficResult?
  @Published private(set) var statisticsError: String?
  @Published private(set) var profileOptions: [StatisticsProfileOption] = []
  @Published private(set) var activeProfileId: String?
  @Published private(set) var isInteractive = false

  static let allProfilesTag = "__all__"

  private let store: CoreStore
  private var cancellables = Set<AnyCancellable>()
  private var profilesSnapshot: [NativeStoredProfile] = []
  private var archivedSnapshot: [String: String] = [:]
  private var historyIds = Set<String>()

  init(store: CoreStore) {
    self.store = store
    // 只订阅统计页真正用到的数据；主轮询每秒刷新快照不会再带着整页重算。
    store.$statistics
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in
        guard let self else { return }
        self.statistics = value
        self.historyIds = Set(value?.profiles ?? [])
        self.rebuildProfileOptions()
      }
      .store(in: &cancellables)
    store.$statisticsError
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in self?.statisticsError = value }
      .store(in: &cancellables)
    store.$profiles
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in
        self?.profilesSnapshot = value
        self?.refreshActiveProfileId()
        self?.rebuildProfileOptions()
      }
      .store(in: &cancellables)
    store.$archivedProfiles
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in
        self?.archivedSnapshot = value
        self?.rebuildProfileOptions()
      }
      .store(in: &cancellables)
    Publishers.CombineLatest(store.$storedActiveProfileId, store.$snapshot.map { $0?.profileId }.removeDuplicates())
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _, _ in self?.refreshActiveProfileId() }
      .store(in: &cancellables)
    Publishers.CombineLatest(store.$isMainWindowVisible, store.$isMenuPanelOpen)
      .map { $0 || $1 }
      .removeDuplicates()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] value in self?.isInteractive = value }
      .store(in: &cancellables)
  }

  private func refreshActiveProfileId() {
    let runningId = store.snapshot?.profileId
    let storedId = store.storedActiveProfileId
    let active: String?
    if let runningId, profilesSnapshot.contains(where: { $0.id == runningId }) {
      active = runningId
    } else if let storedId, profilesSnapshot.contains(where: { $0.id == storedId }) {
      active = storedId
    } else {
      active = profilesSnapshot.first?.id
    }
    if activeProfileId != active { activeProfileId = active }
  }

  private func rebuildProfileOptions() {
    var options: [StatisticsProfileOption] = []
    var seen = Set<String>()
    for profile in profilesSnapshot where seen.insert(profile.id).inserted {
      options.append(StatisticsProfileOption(id: profile.id, name: profile.name, archived: false))
    }
    // 首次进入时统计结果还没回来，先列出全部已删除订阅；拿到内核返回的历史订阅列表后只保留仍有记录的。
    let archivedIds = archivedSnapshot.keys.filter { id in
      !seen.contains(id) && (statistics == nil || historyIds.contains(id) || selectedProfileId == id)
    }.sorted { (archivedSnapshot[$0] ?? "") < (archivedSnapshot[$1] ?? "") }
    for id in archivedIds {
      options.append(StatisticsProfileOption(id: id, name: archivedSnapshot[id] ?? "已删除的订阅", archived: true))
    }
    // 更早删除、未记录名称但本地仍保有历史记录的订阅：按 id 后缀列出，仍可单独查看。
    for id in historyIds.sorted() where !seen.contains(id) && archivedSnapshot[id] == nil {
      options.append(StatisticsProfileOption(id: id, name: "已删除订阅（\(String(id.suffix(8)))）", archived: true))
    }
    if options != profileOptions { profileOptions = options }
  }

  var isAllProfiles: Bool { selectedProfileId == Self.allProfilesTag }
  var effectiveProfileId: String? {
    if isAllProfiles { return nil }
    if let selected = selectedProfileId, profileOptions.contains(where: { $0.id == selected }) { return selected }
    if let activeProfileId { return activeProfileId }
    return profileOptions.first?.id
  }
  var hasSources: Bool { !profileOptions.isEmpty || activeProfileId != nil }
}

/// 流量统计区块（嵌入「日志与统计」页）：按当前配置展示日汇总、趋势和域名排行。
struct StatisticsContent: View {
  private let store: CoreStore
  @StateObject private var model: StatisticsViewModel

  init(store: CoreStore) {
    self.store = store
    _model = StateObject(wrappedValue: StatisticsViewModel(store: store))
  }

  private var result: NativeTrafficResult? { model.statistics }
  private var isAllProfiles: Bool { model.isAllProfiles }
  private var effectiveProfileId: String? { model.effectiveProfileId }
  private var todayKey: String { result?.today ?? nodexTodayKey() }

  private var periodRows: [NativeTrafficDay] {
    let rows = result?.rows ?? []
    return rows.filter { $0.date >= cutoffKey && $0.date <= todayKey }.sorted { $0.date < $1.date }
  }

  private var cutoffKey: String {
    let formatter = Self.utcDayFormatter
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    guard let today = formatter.date(from: todayKey),
          let cutoff = calendar.date(byAdding: .day, value: -(model.days - 1), to: today) else { return todayKey }
    return formatter.string(from: cutoff)
  }

  private var uploadTotal: Int64 { periodRows.reduce(0) { $0 + ($1.upload ?? 0) } }
  private var downloadTotal: Int64 { periodRows.reduce(0) { $0 + ($1.download ?? 0) } }
  private var grandTotal: Int64 { uploadTotal + downloadTotal }

  private var dayOptions: [Int] {
    let retention = result?.retentionDays ?? 7
    var options = [1, 7, 30, 90].filter { $0 <= retention }
    if retention > 0, !options.contains(retention) { options.append(retention) }
    return options.isEmpty ? [1] : options
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      notices
      if model.profileOptions.isEmpty && model.activeProfileId == nil && result?.rows?.isEmpty != false {
        NodexNotice(symbol: "tray", text: "尚未读取到配置，无法统计流量。", tint: .secondary)
      } else {
        controls
        summaryCards
        trendCard
        rankingCard
      }
    }
    .onDisappear { store.clearStatisticsCache() }
    .task(id: "\(isAllProfiles ? "all" : (effectiveProfileId ?? ""))-\(model.profileOptions.count)-\(model.days)-\(model.rankingPage)-\(model.isInteractive)") {
      guard model.isInteractive else { return }
      while !Task.isCancelled, model.isInteractive {
        await store.refreshStatistics(days: model.days, page: model.rankingPage, profileId: effectiveProfileId, allProfiles: isAllProfiles)
        do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
      }
    }
    .onChange(of: result?.retentionDays) { _, retention in
      if let retention, !dayOptions.contains(model.days) { model.days = min(retention, 7) }
    }
    .onChange(of: model.days) { _, _ in model.rankingPage = 1 }
    .onChange(of: model.selectedProfileId) { _, _ in model.rankingPage = 1 }
  }

  @ViewBuilder private var notices: some View {
    if let error = model.statisticsError {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "读取流量统计失败：\(error)", tint: .orange)
    }
  }

  private var controls: some View {
    HStack(spacing: 18) {
      HStack(spacing: 8) {
        Text("统计订阅").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
        Picker("统计订阅", selection: Binding(
          get: { isAllProfiles ? StatisticsViewModel.allProfilesTag : (effectiveProfileId ?? "") },
          set: { model.selectedProfileId = $0 }
        )) {
          Text("全部订阅").tag(StatisticsViewModel.allProfilesTag)
          ForEach(model.profileOptions) { option in
            Text(option.archived ? "\(option.name)（已删除）" : option.name).tag(option.id)
          }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(width: 190)
      }
      Spacer(minLength: 12)
      HStack(spacing: 8) {
        Text("统计区间").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
        Picker("统计区间", selection: $model.days) {
          ForEach(dayOptions, id: \.self) { days in
            Text(days == 1 ? "今天" : "近 \(days) 天").tag(days)
          }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .frame(width: 118)
      }
    }
    .nodexCard(padding: 12)
  }

  private var summaryCards: some View {
    HStack(spacing: 14) {
      StatMetricCard(title: "区间上传", value: nodexBytes(uploadTotal), tint: .blue)
      StatMetricCard(title: "区间下载", value: nodexBytes(downloadTotal), tint: .green)
      StatMetricCard(title: "区间合计", value: nodexBytes(grandTotal), tint: Color.accentColor)
    }
  }

  private var trendCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        NodexSectionTitle("流量趋势 · " + (model.days == 1 ? "今天" : "近 \(model.days) 天"))
        Spacer()
        if let retention = result?.retentionDays {
          Text("本地保留 \(retention) 天").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.68))
        }
      }
      if periodRows.isEmpty {
        Text("所选区间内暂无流量记录。").font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.76))
      } else {
        trendControls
        trendReadoutLine
        trendHeatmap
        Divider().opacity(0.4)
        dailyRows
      }
    }
    .nodexCard()
  }

  private var trendControls: some View {
    HStack(spacing: 10) {
      Picker("显示", selection: $model.seriesFilter) {
        Text("两者").tag("both")
        Text("下载").tag("download")
        Text("上传").tag("upload")
      }
      .labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 172)
      heatLegend
      Spacer(minLength: 0)
    }
  }

  /// 悬停读数独占一行、固定高度，不挤压上方控件，也不因文字长短产生跳动。
  private var trendReadoutLine: some View {
    HStack(spacing: 8) {
      if let key = model.hoveredDateKey, let day = trendDays.first(where: { $0.key == key }) {
        Text(shortDate(day.key))
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(.primary)
          .monospacedDigit()
        Text("↑ \(nodexBytes(day.upload))")
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(Color.blue)
          .monospacedDigit()
        Text("↓ \(nodexBytes(day.download))")
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(Color.green)
          .monospacedDigit()
        Text("合计 \(nodexBytes(day.upload + day.download))")
          .font(.system(size: 11.5))
          .foregroundStyle(.primary.opacity(0.82))
          .monospacedDigit()
      }
      Spacer(minLength: 0)
    }
    .frame(height: 16, alignment: .leading)
  }

  private var heatLegend: some View {
    HStack(spacing: 10) {
      if model.seriesFilter != "upload" { rampLegend(color: .green, label: "下载") }
      if model.seriesFilter != "download" { rampLegend(color: .blue, label: "上传") }
    }
  }

  private func rampLegend(color: Color, label: String) -> some View {
    HStack(spacing: 3) {
      Text(label).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.72))
      Text("少").font(.system(size: 10)).foregroundStyle(.primary.opacity(0.55))
      ForEach(0...4, id: \.self) { level in
        RoundedRectangle(cornerRadius: 2, style: .continuous)
          .fill(heatColor(level, base: color))
          .frame(width: 9, height: 9)
      }
      Text("多").font(.system(size: 10)).foregroundStyle(.primary.opacity(0.55))
    }
  }

  // MARK: - 趋势热力图（GitHub 提交热力图样式）

  private struct TrendDay: Identifiable {
    let key: String
    let date: Date
    let weekday: Int
    let upload: Int64
    let download: Int64
    var id: String { key }
  }

  private static let weekdayNames = ["一", "二", "三", "四", "五", "六", "日"]
  private static let monthNames = ["1月", "2月", "3月", "4月", "5月", "6月", "7月", "8月", "9月", "10月", "11月", "12月"]

  private var utcCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
  }

  private static let utcDayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()

  /// 区间内每一天（含没有记录的日子），按 UTC 自然日对齐。
  private var trendDays: [TrendDay] {
    let formatter = Self.utcDayFormatter
    let calendar = utcCalendar
    guard let start = formatter.date(from: cutoffKey), let end = formatter.date(from: todayKey) else { return [] }
    var byKey: [String: NativeTrafficDay] = [:]
    for row in result?.rows ?? [] { byKey[row.date] = row }
    var days: [TrendDay] = []
    var cursor = start
    while cursor <= end {
      let key = formatter.string(from: cursor)
      let row = byKey[key]
      let weekday = (calendar.component(.weekday, from: cursor) + 5) % 7
      days.append(TrendDay(key: key, date: cursor, weekday: weekday, upload: row?.upload ?? 0, download: row?.download ?? 0))
      guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
      cursor = next
    }
    return days
  }

  /// 按周分列：每列 7 格（周一到周日），区间外的位置留空。
  private var trendWeeks: [[TrendDay?]] {
    var weeks: [[TrendDay?]] = []
    var current = [TrendDay?](repeating: nil, count: 7)
    for day in trendDays {
      current[day.weekday] = day
      if day.weekday == 6 {
        weeks.append(current)
        current = [TrendDay?](repeating: nil, count: 7)
      }
    }
    if current.contains(where: { $0 != nil }) { weeks.append(current) }
    return weeks
  }

  /// GitHub 贡献热力图原版尺寸：11pt 方格、3pt 间距。列数放不下时先缩到 8pt，仍放不下才横向滚动。
  private func heatMetrics(availableWidth: CGFloat, columns: Int) -> (cell: CGFloat, scrolls: Bool) {
    let labelWidth: CGFloat = 20
    let gap: CGFloat = 3
    let usable = max(0, availableWidth - labelWidth - gap - CGFloat(max(0, columns - 1)) * gap)
    let fitted = columns > 0 ? floor(usable / CGFloat(columns)) : 11
    if fitted >= 11 { return (11, false) }
    if fitted >= 8 { return (fitted, false) }
    return (8, true)
  }

  /// 分位数阈值：按当前区间的数据自适应，异常大值不会把其余天数压成同一档。
  private func quartileThresholds(_ values: [Int64]) -> [Int64] {
    let nonZero = values.filter { $0 > 0 }.sorted()
    guard nonZero.count > 1, nonZero.first != nonZero.last else { return [] }
    func quantile(_ p: Double) -> Int64 { nonZero[min(nonZero.count - 1, Int(Double(nonZero.count - 1) * p))] }
    return [quantile(0.25), quantile(0.5), quantile(0.75)]
  }

  private func heatLevel(_ value: Int64, _ thresholds: [Int64]) -> Int {
    guard value > 0 else { return 0 }
    guard !thresholds.isEmpty else { return 2 }
    var level = 1
    for threshold in thresholds where value > threshold { level += 1 }
    return min(level, 4)
  }

  private func heatColor(_ level: Int, base: Color) -> Color {
    switch level {
    case 1: return base.opacity(0.28)
    case 2: return base.opacity(0.48)
    case 3: return base.opacity(0.72)
    case 4: return base.opacity(0.98)
    default: return Color.primary.opacity(0.07)
    }
  }

  private func monthLabel(for week: [TrendDay?]) -> String {
    guard let first = week.compactMap({ $0 }).first else { return "" }
    let calendar = utcCalendar
    guard calendar.component(.day, from: first.date) <= 7 else { return "" }
    return Self.monthNames[calendar.component(.month, from: first.date) - 1]
  }

  private var trendHeatmap: some View {
    let days = trendDays
    let uploadThresholds = quartileThresholds(days.map(\.upload))
    let downloadThresholds = quartileThresholds(days.map(\.download))
    let weeks = trendWeeks
    return GeometryReader { proxy in
      let metrics = heatMetrics(availableWidth: proxy.size.width, columns: weeks.count)
      let grid = heatGrid(size: metrics.cell, weeks: weeks, uploadThresholds: uploadThresholds, downloadThresholds: downloadThresholds)
      if metrics.scrolls {
        ScrollView(.horizontal, showsIndicators: false) { grid }
      } else {
        grid
      }
    }
    .frame(height: 112, alignment: .top)
  }

  private func heatGrid(size: CGFloat, weeks: [[TrendDay?]], uploadThresholds: [Int64], downloadThresholds: [Int64]) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 3) {
        Color.clear.frame(width: 20, height: 1)
        ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
          Text(monthLabel(for: week))
            .font(.system(size: 9.5))
            .foregroundStyle(.primary.opacity(0.55))
            .frame(minWidth: size, alignment: .leading)
        }
      }
      HStack(alignment: .top, spacing: 3) {
        VStack(spacing: 3) {
          ForEach(0..<7, id: \.self) { index in
            Text(index % 2 == 0 ? Self.weekdayNames[index] : "")
              .font(.system(size: 9.5))
              .foregroundStyle(.primary.opacity(0.55))
              .frame(width: 20, height: size, alignment: .trailing)
          }
        }
        ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
          VStack(spacing: 3) {
            ForEach(0..<7, id: \.self) { index in
              if let day = week[index] {
                heatCell(day, upload: heatLevel(day.upload, uploadThresholds), download: heatLevel(day.download, downloadThresholds), size: size)
              } else {
                Color.clear.frame(width: size, height: size)
              }
            }
          }
        }
      }
    }
  }

  private func heatCell(_ day: TrendDay, upload: Int, download: Int, size: CGFloat) -> some View {
    let showUpload = model.seriesFilter != "download"
    let showDownload = model.seriesFilter != "upload"
    return ZStack {
      if showUpload && showDownload {
        HStack(spacing: 0) {
          Rectangle().fill(heatColor(download, base: .green)).frame(width: size / 2)
          Rectangle().fill(heatColor(upload, base: .blue)).frame(width: size / 2)
        }
      } else if showDownload {
        Rectangle().fill(heatColor(download, base: .green))
      } else {
        Rectangle().fill(heatColor(upload, base: .blue))
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 2, style: .continuous)
        .stroke(model.hoveredDateKey == day.key ? Color.primary.opacity(0.6) : Color.clear, lineWidth: 1)
    )
    .onHover { inside in
      if inside {
        model.hoveredDateKey = day.key
      } else if model.hoveredDateKey == day.key {
        model.hoveredDateKey = nil
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(day.key) 上传 \(nodexBytes(day.upload)) 下载 \(nodexBytes(day.download))")
  }

  private var dailyRows: some View {
    VStack(spacing: 8) {
      ForEach(periodRows.reversed(), id: \.date) { row in
        HStack(spacing: 10) {
          Text(fullDate(row.date)).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary).frame(width: 104, alignment: .leading)
          Circle().fill(Color.blue).frame(width: 6, height: 6)
          Text("↑ \(nodexBytes(row.upload))").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.82)).monospacedDigit()
          Circle().fill(Color.green).frame(width: 6, height: 6)
          Text("↓ \(nodexBytes(row.download))").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.82)).monospacedDigit()
          Spacer(minLength: 6)
          Text(nodexBytes((row.upload ?? 0) + (row.download ?? 0))).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
        }
      }
    }
  }

  private var rankingCard: some View {
    let rows = result?.breakdown?.rows ?? []
    let total = max(Int64(1), rows.reduce(0) { $0 + ($1.upload ?? 0) + ($1.download ?? 0) })
    return VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        NodexSectionTitle("目标域名排行")
        Spacer()
        Text("共 \(rankingTotal) 项").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.68))
      }
      if rows.isEmpty {
        Text("所选区间内暂无域名流量明细。").font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.76))
      } else {
        VStack(spacing: 11) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            let rowTotal = (row.upload ?? 0) + (row.download ?? 0)
            VStack(alignment: .leading, spacing: 5) {
              HStack(spacing: 8) {
                Text("\((rankingPage - 1) * rankingPageSize + index + 1)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary.opacity(0.62)).frame(width: 18, alignment: .leading)
                Text(row.other == true ? "其他" : row.name)
                  .font(.system(size: 12.5, weight: .medium))
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .textSelection(.enabled)
                  .contextMenu {
                    if row.other != true {
                      Button("复制域名") { copyRankingName(row.name) }
                    }
                  }
                if let label = row.label, !label.isEmpty {
                  Text(label).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.66)).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("↑ \(nodexBytes(row.upload))  ↓ \(nodexBytes(row.download))").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.82)).monospacedDigit()
                Text(nodexBytes(rowTotal)).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).monospacedDigit().frame(minWidth: 68, alignment: .trailing)
              }
              GeometryReader { proxy in
                ZStack(alignment: .leading) {
                  Capsule().fill(NodexTheme.subtleFill)
                  Capsule().fill(Color.accentColor.opacity(0.78)).frame(width: max(2, proxy.size.width * CGFloat(rowTotal) / CGFloat(total)))
                }
              }
              .frame(height: 4)
              .padding(.leading, 26)
            }
          }
        }
        if rankingPageCount > 1 {
          Divider().opacity(0.4)
          HStack(spacing: 10) {
            let first = (rankingPage - 1) * rankingPageSize + 1
            let last = min(rankingTotal, first + rankingPageSize - 1)
            Text("第 \(first)–\(last) 项").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.76)).monospacedDigit()
            Spacer()
            Button("上一页") { model.rankingPage = max(1, rankingPage - 1) }
              .buttonStyle(.bordered).controlSize(.small).disabled(rankingPage <= 1)
            Text("第 \(rankingPage) / \(rankingPageCount) 页").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
            Button("下一页") { model.rankingPage = min(rankingPageCount, rankingPage + 1) }
              .buttonStyle(.bordered).controlSize(.small).disabled(rankingPage >= rankingPageCount)
          }
        }
      }
    }
    .nodexCard()
  }

  private var rankingPageSize: Int { max(1, result?.breakdown?.pageSize ?? 10) }
  private var rankingTotal: Int { result?.breakdown?.total ?? (result?.breakdown?.rows?.count ?? 0) }
  private var rankingPage: Int { result?.breakdown?.page ?? model.rankingPage }
  private var rankingPageCount: Int { max(1, Int(ceil(Double(rankingTotal) / Double(rankingPageSize)))) }

  private func copyRankingName(_ name: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(name, forType: .string)
  }

  private func shortDate(_ date: String) -> String {
    let parts = date.split(separator: "-")
    guard parts.count == 3 else { return date }
    return "\(Int(parts[1]) ?? 0)/\(Int(parts[2]) ?? 0)"
  }

  private func fullDate(_ date: String) -> String {
    let parts = date.split(separator: "-")
    guard parts.count == 3 else { return date }
    return "\(parts[1])-\(parts[2])"
  }
}

private struct StatMetricCard: View {
  let title: String
  let value: String
  let tint: Color

  var body: some View {
    HStack(spacing: 10) {
      RoundedRectangle(cornerRadius: 2, style: .continuous).fill(tint).frame(width: 4, height: 34)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.72))
        Text(value).font(.system(size: 21, weight: .semibold, design: .rounded)).foregroundStyle(.primary).monospacedDigit()
      }
      Spacer(minLength: 0)
    }
    .nodexCard(padding: 16)
  }
}
