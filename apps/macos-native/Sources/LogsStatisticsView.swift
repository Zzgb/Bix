import SwiftUI

/// 「日志与统计」合并页：先展示流量统计，再展示运行日志；两个主分区标题统一分级。
struct LogsStatisticsView: View {
  var body: some View {
    PageScaffold(title: "日志与统计") {
      VStack(alignment: .leading, spacing: 16) {
        MajorSectionHeader(symbol: "chart.bar.fill", title: "流量统计")
        StatisticsContent(store: CoreStore.shared)
      }
      Divider().opacity(0.5).padding(.vertical, 4)
      VStack(alignment: .leading, spacing: 16) {
        MajorSectionHeader(symbol: "doc.text.fill", title: "运行日志")
        LogsContent(store: CoreStore.shared)
      }
    }
  }
}

private struct MajorSectionHeader: View {
  let symbol: String
  let title: String
  var subtitle: String? = nil

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor)
        .frame(width: 28, height: 28).background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      VStack(alignment: .leading, spacing: 1) {
        Text(title).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(.primary)
        if let subtitle {
          Text(subtitle).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.7))
        }
      }
      Spacer()
    }
  }
}
