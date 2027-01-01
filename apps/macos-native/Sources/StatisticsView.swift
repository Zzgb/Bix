import Charts
import Foundation
import SwiftUI

@MainActor
private final class StatisticsViewModel: ObservableObject {
  @Published var days: Int = 7
  @Published var selectedProfileId: String?
  @Published var hoveredDay: Date?
}

/// 流量统计区块（嵌入「日志与统计」页）：按当前配置展示日汇总、趋势和域名排行。
struct StatisticsContent: View {
  @EnvironmentObject private var store: CoreStore
  @StateObject private var model = StatisticsViewModel()

  private static let allProfilesTag = "__all__"
  private var result: NativeTrafficResult? { store.statistics }
  private var isAllProfiles: Bool { model.selectedProfileId == Self.allProfilesTag }
  private var effectiveProfileId: String? {
    if isAllProfiles { return nil }
    if let selected = model.selectedProfileId, store.profiles.contains(where: { $0.id == selected }) { return selected }
    return store.activeProfileId
  }
  private var effectiveProfileName: String {
    if isAllProfiles { return "全部订阅（\(store.profiles.count) 个）" }
    if let id = effectiveProfileId, let profile = store.profiles.first(where: { $0.id == id }) { return profile.name }
    return store.airportName
  }
  private var todayKey: String { result?.today ?? nodexTodayKey() }

  private var periodRows: [NativeTrafficDay] {
    let rows = result?.rows ?? []
    return rows.filter { $0.date >= cutoffKey && $0.date <= todayKey }.sorted { $0.date < $1.date }
  }

  private var cutoffKey: String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd"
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
      if store.activeProfile == nil {
        NodexNotice(symbol: "tray", text: "尚未读取到配置，无法统计流量。", tint: .secondary)
      } else {
        controls
        summaryCards
        trendCard
        rankingCard
      }
    }
    .onDisappear { store.clearStatisticsCache() }
    .task(id: "\(isAllProfiles ? "all" : (effectiveProfileId ?? ""))-\(store.profiles.count)-\(model.days)-\(store.isInteractive)") {
      guard store.isInteractive else { return }
      while !Task.isCancelled, store.isInteractive {
        await store.refreshStatistics(days: model.days, profileId: effectiveProfileId, allProfiles: isAllProfiles)
        do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
      }
    }
    .onChange(of: result?.retentionDays) { _, retention in
      if let retention, !dayOptions.contains(model.days) { model.days = min(retention, 7) }
    }
  }

  @ViewBuilder private var notices: some View {
    if let error = store.statisticsError {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "读取流量统计失败：\(error)", tint: .orange)
    }
  }

  private var controls: some View {
    HStack(spacing: 18) {
      HStack(spacing: 8) {
        Text("统计订阅").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
        Picker("统计订阅", selection: Binding(
          get: { isAllProfiles ? Self.allProfilesTag : (effectiveProfileId ?? "") },
          set: { model.selectedProfileId = $0 }
        )) {
          Text("全部订阅").tag(Self.allProfilesTag)
          ForEach(store.profiles) { profile in Text(profile.name).tag(profile.id) }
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
          Text("本地保留 \(retention) 天 · 每 5 秒刷新").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.68))
        }
      }
      if periodRows.isEmpty {
        Text("所选区间内暂无流量记录。").font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.76))
      } else {
        trendReadout
        if periodRows.count < 2 { trendBars } else { trendChart }
        Divider().opacity(0.4)
        dailyRows
      }
    }
    .nodexCard()
  }

  private var trendReadout: some View {
    HStack(spacing: 10) {
      legendChip(color: .blue, label: "上传")
      legendChip(color: .green, label: "下载")
      Spacer(minLength: 8)
      if let hovered = hoveredRow(in: periodRows) {
        Text("\(shortDate(hovered.date))  ↑ \(nodexBytes(hovered.upload))  ↓ \(nodexBytes(hovered.download))  合计 \(nodexBytes((hovered.upload ?? 0) + (hovered.download ?? 0)))")
          .font(.system(size: 11.5, weight: .medium))
          .foregroundStyle(.primary.opacity(0.82))
          .monospacedDigit()
          .transition(.opacity)
      } else {
        Text("悬停查看每日明细").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.58))
      }
    }
  }

  private func legendChip(color: Color, label: String) -> some View {
    HStack(spacing: 4) {
      Circle().fill(color.opacity(0.85)).frame(width: 7, height: 7)
      Text(label).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.72))
    }
  }

  /// 主流趋势样式：下载绿色渐变垫底、上传蓝色渐变叠加的平滑面积图，悬停带十字线与读数。
  private var trendChart: some View {
    let rows = periodRows
    return Chart {
      ForEach(rows, id: \.date) { row in
        let total = (row.upload ?? 0) + (row.download ?? 0)
        AreaMark(
          x: .value("日期", chartDate(row.date), unit: .day),
          y: .value("流量", total)
        )
        .interpolationMethod(.catmullRom)
        .foregroundStyle(LinearGradient(colors: [Color.blue.opacity(0.30), Color.blue.opacity(0.03)], startPoint: .top, endPoint: .bottom))
        AreaMark(
          x: .value("日期", chartDate(row.date), unit: .day),
          y: .value("下载", row.download ?? 0)
        )
        .interpolationMethod(.catmullRom)
        .foregroundStyle(LinearGradient(colors: [Color.green.opacity(0.34), Color.green.opacity(0.04)], startPoint: .top, endPoint: .bottom))
        LineMark(
          x: .value("日期", chartDate(row.date), unit: .day),
          y: .value("流量", total)
        )
        .interpolationMethod(.catmullRom)
        .foregroundStyle(Color.blue.opacity(0.8))
        .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round))
      }
      if let hovered = hoveredRow(in: rows) {
        RuleMark(x: .value("日期", chartDate(hovered.date), unit: .day))
          .foregroundStyle(Color.primary.opacity(0.14))
        PointMark(
          x: .value("日期", chartDate(hovered.date), unit: .day),
          y: .value("流量", (hovered.upload ?? 0) + (hovered.download ?? 0))
        )
        .symbolSize(36)
        .foregroundStyle(Color.blue)
      }
    }
    .chartXAxis {
      AxisMarks(values: .automatic(desiredCount: 6)) { _ in
        AxisGridLine().foregroundStyle(.primary.opacity(0.07))
        AxisValueLabel(centered: true)
          .font(.system(size: 9.5))
          .foregroundStyle(.primary.opacity(0.62))
      }
    }
    .chartYAxis {
      AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine().foregroundStyle(.primary.opacity(0.07))
        AxisValueLabel {
          if let bytes = value.as(Int64.self) {
            Text(nodexBytes(bytes))
              .font(.system(size: 9.5))
              .foregroundStyle(.primary.opacity(0.62))
              .monospacedDigit()
          }
        }
      }
    }
    .chartOverlay { proxy in
      GeometryReader { _ in
        Rectangle().fill(Color.clear)
          .contentShape(Rectangle())
          .onContinuousHover { phase in
            switch phase {
            case .active(let location):
              if let day = proxy.value(at: location, as: (Date, Int64).self)?.0 {
                model.hoveredDay = day
              }
            case .ended:
              model.hoveredDay = nil
            }
          }
      }
    }
    .frame(height: 176)
    .animation(.easeOut(duration: 0.12), value: model.hoveredDay)
  }

  private func hoveredRow(in rows: [NativeTrafficDay]) -> NativeTrafficDay? {
    guard let day = model.hoveredDay else { return nil }
    return rows.min { abs(chartDate($0.date).timeIntervalSince(day)) < abs(chartDate($1.date).timeIntervalSince(day)) }
  }

  private func chartDate(_ key: String) -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd"
    return (formatter.date(from: key) ?? Date()).addingTimeInterval(12 * 3600)
  }

  private var trendBars: some View {
    let maxTotal = max(Int64(1), periodRows.map { ($0.upload ?? 0) + ($0.download ?? 0) }.max() ?? 1)
    return HStack(alignment: .bottom, spacing: 6) {
      ForEach(periodRows, id: \.date) { row in
        let upload = row.upload ?? 0
        let download = row.download ?? 0
        let total = upload + download
        VStack(spacing: 5) {
          Spacer(minLength: 0)
          VStack(spacing: 1) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
              .fill(Color.blue.opacity(0.85))
              .frame(height: total > 0 ? max(1, CGFloat(upload) / CGFloat(maxTotal) * 104) : 1)
              .opacity(upload > 0 ? 1 : 0)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
              .fill(Color.green.opacity(0.85))
              .frame(height: total > 0 ? max(1, CGFloat(download) / CGFloat(maxTotal) * 104) : 1)
              .opacity(download > 0 ? 1 : 0)
          }
          .frame(maxWidth: .infinity)
          Text(shortDate(row.date)).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.primary.opacity(0.68)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.date) 上传 \(nodexBytes(upload)) 下载 \(nodexBytes(download))")
      }
    }
    .frame(height: 136)
    .padding(.top, 4)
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
        Text("共 \(result?.breakdown?.total ?? rows.count) 项 · 不含网址路径").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.68))
      }
      if rows.isEmpty {
        Text("所选区间内暂无域名流量明细。").font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.76))
      } else {
        VStack(spacing: 11) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            let rowTotal = (row.upload ?? 0) + (row.download ?? 0)
            VStack(alignment: .leading, spacing: 5) {
              HStack(spacing: 8) {
                Text("\(index + 1)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary.opacity(0.62)).frame(width: 18, alignment: .leading)
                Text(row.other == true ? "其他" : row.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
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
      }
    }
    .nodexCard()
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
