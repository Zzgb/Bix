import SwiftUI

/// 首页内嵌的活跃连接胶囊：默认收起只显示“活跃连接 + 连接数”，点击展开显示分页明细。
struct ConnectionsSection: View {
  @EnvironmentObject private var store: CoreStore
  @Environment(\.pageScrollTo) private var scrollTo
  @StateObject private var model = ConnectionsViewModel()

  private var activeCount: Int {
    store.isRunning ? (store.snapshot?.recordCounts?.connections ?? store.connectionsActiveCount) : 0
  }

  var body: some View {
    VStack(spacing: 0) {
      Button {
        withAnimation(.easeInOut(duration: 0.2)) { model.expanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "link.circle.fill").font(.system(size: 13.5, weight: .medium)).foregroundStyle(Color.accentColor)
          Text("活跃连接").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
          Text("\(activeCount)")
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.accentColor).monospacedDigit()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Color.accentColor.opacity(0.13)))
          if model.expanded && store.isRunning {
            Text("共 \(store.connectionsMatchedCount) 条 · 每页 \(store.connectionsPageSize) 条")
              .font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.62)).monospacedDigit()
          }
          Spacer(minLength: 8)
          if !store.isRunning {
            Text("连接后实时更新").font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.58))
          }
          Image(systemName: "chevron.down")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.primary.opacity(0.7))
            .rotationEffect(.degrees(model.expanded ? 180 : 0))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("活跃连接 \(activeCount) 条，\(model.expanded ? "收起" : "展开")连接明细")
      .accessibilityValue(model.expanded ? "已展开" : "已收起")

      if model.expanded {
        Divider().opacity(0.5)
        if !store.isRunning {
          HStack(spacing: 12) {
            Image(systemName: "link").font(.system(size: 18, weight: .medium)).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 3) {
              Text("连接后这里会实时显示活跃连接").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
              Text("包含目标、归属进程、命中规则、出口策略与实时流量").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.72))
            }
            Spacer(minLength: 0)
          }
          .padding(16)
        } else {
          sortBar
          if let error = store.connectionsError {
            NodexNotice(symbol: "exclamationmark.triangle.fill", text: "读取连接失败：\(error)", tint: .orange)
              .padding(12)
          }
          if store.connections.isEmpty {
            Text("当前没有活跃连接。").font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.76))
              .frame(maxWidth: .infinity, alignment: .leading).padding(16)
          } else {
            connectionsContent
          }
        }
      }
    }
    .background(RoundedRectangle(cornerRadius: model.expanded ? 18 : 19, style: .continuous).fill(NodexTheme.cardBackground))
    .overlay(RoundedRectangle(cornerRadius: model.expanded ? 18 : 19, style: .continuous).strokeBorder(NodexTheme.cardBorder, lineWidth: 1))
    .clipShape(RoundedRectangle(cornerRadius: model.expanded ? 18 : 19, style: .continuous))
    .onDisappear { store.clearConnectionsCache() }
    .onChange(of: store.focusedConnectionToken) { _, _ in applyPendingFocus() }
    .onAppear { applyPendingFocus() }
    .task(id: "\(model.expanded)-\(store.isRunning)-\(store.isInteractive)") {
      guard model.expanded, store.isInteractive, store.isRunning else { return }
      while !Task.isCancelled, store.isInteractive, store.isRunning, model.expanded {
        await store.refreshConnections()
        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
      }
    }
  }

  /// 菜单里点了某条连接：展开列表、回到第一页、滚动定位并闪烁。
  /// 主窗口若停在别的页面，切回首页后连接区才出现，所以 onAppear 也要补做一次。
  private func applyPendingFocus() {
    guard let id = store.focusedConnectionId, model.handledFocusToken != store.focusedConnectionToken else { return }
    model.handledFocusToken = store.focusedConnectionToken
    withAnimation(.easeInOut(duration: 0.2)) { model.expanded = true }
    Task { @MainActor in
      // 菜单列表按时间倒序取最新几条，目标连接通常就在第一页；等列表刷新出来再定位。
      store.setConnectionsPage(0)
      try? await Task.sleep(nanoseconds: 1_400_000_000)
      model.flashId = id
      scrollTo("conn-\(id)")
      for step in [0.30, 0.08, 0.30, 0.08, 0.22] {
        model.flashOpacity = step
        try? await Task.sleep(nanoseconds: 300_000_000)
      }
      model.flashOpacity = 0
    }
  }

  private var sortBar: some View {
    HStack(spacing: 8) {
      Image(systemName: "arrow.up.arrow.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
      Text("排序").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
      Picker("排序", selection: Binding(get: { store.connectionSort }, set: { store.setConnectionSort($0) })) {
        Text("持续时间").tag("time")
        Text("上传流量").tag("upload")
        Text("下载流量").tag("download")
        Text("总流量").tag("traffic")
      }
      .labelsHidden().pickerStyle(.menu).frame(width: 104).controlSize(.small)
      Button { store.toggleConnectionSortDirection() } label: {
        HStack(spacing: 4) {
          Image(systemName: store.connectionSortDescending ? "arrow.down" : "arrow.up").font(.system(size: 10.5, weight: .semibold))
          Text(store.connectionSortDirectionLabel).font(.system(size: 11.5, weight: .medium))
        }
      }
      .buttonStyle(.bordered).controlSize(.small)
      .help(store.connectionSort == "time" ? "切换持续时间排序方向（最短优先 / 最长优先）" : "切换流量排序方向（从高到低 / 从低到高）")
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 14).padding(.vertical, 7)
    .background(NodexTheme.subtleFill.opacity(0.5))
    .overlay(alignment: .bottom) { Divider().opacity(0.4) }
  }

  private var connectionsContent: some View {
    VStack(spacing: 0) {
      ForEach(Array(store.connections.enumerated()), id: \.element.id) { index, row in
        ConnectionRow(record: row, busy: store.busy, ruleAction: { store.requestRuleAdd(for: row) }, closeAction: { store.closeConnection(row.id) })
          .id("conn-\(row.id)")
          .background(
            Color.accentColor
              .opacity(model.flashId == row.id ? model.flashOpacity : 0)
              .animation(.easeInOut(duration: 0.28), value: model.flashOpacity)
          )
        if index < store.connections.count - 1 {
          Divider().opacity(0.4).padding(.horizontal, 14)
        }
      }
      if store.connectionsPageCount > 1 {
        Divider().opacity(0.5)
        HStack(spacing: 10) {
          let start = store.connectionsPage * store.connectionsPageSize + 1
          let end = min(store.connectionsMatchedCount, start + store.connectionsPageSize - 1)
          Text("第 \(start)–\(end) 条，共 \(store.connectionsMatchedCount) 条").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.76)).monospacedDigit()
          Spacer()
          Button("上一页") { store.setConnectionsPage(store.connectionsPage - 1) }
            .buttonStyle(.bordered).controlSize(.small).disabled(store.connectionsPage <= 0)
          Text("第 \(store.connectionsPage + 1) / \(store.connectionsPageCount) 页").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
          Button("下一页") { store.setConnectionsPage(store.connectionsPage + 1) }
            .buttonStyle(.bordered).controlSize(.small).disabled(store.connectionsPage >= store.connectionsPageCount - 1)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(NodexTheme.subtleFill.opacity(0.7))
      }
    }
  }
}

private final class ConnectionsViewModel: ObservableObject {
  @Published var expanded = false
  /// 从菜单跳转过来要高亮的连接 id 与当前闪烁透明度。
  @Published var flashId: String?
  @Published var flashOpacity: Double = 0
  /// 已处理过的跳转 token，避免重复触发。
  @Published var handledFocusToken = 0
}

private struct ConnectionRow: View {
  let record: NativeConnectionRecord
  let busy: Bool
  let ruleAction: () -> Void
  let closeAction: () -> Void

  private var title: String {
    if let host = record.destinationHost, !host.isEmpty { return host }
    if let destination = record.destination, !destination.isEmpty { return destination }
    return "未知目标"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .center, spacing: 10) {
        Text(title)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.middle)
          .textSelection(.enabled)
        if let process = record.process, !process.isEmpty {
          Text(process)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.13), in: Capsule())
        }
        Spacer(minLength: 6)
        Text("↑ \(nodexBytes(record.upload))  ↓ \(nodexBytes(record.download))")
          .font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
        Button { ruleAction() } label: {
          Label("规则", systemImage: "plus.circle")
            .font(.system(size: 11.5, weight: .semibold))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("以该连接的目标域名预填一条规则")
        Button("断开") { closeAction() }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .disabled(busy)
      }
      HStack(spacing: 14) {
        if let address = record.destinationAddress, !address.isEmpty {
          Text(address).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1).truncationMode(.middle)
        }
        if let network = record.network, !network.isEmpty {
          Text("\(network)\(record.inbound.map { " · \($0)" } ?? "")").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72))
        }
        Spacer(minLength: 6)
        if let outbound = record.outbound ?? record.chain, !outbound.isEmpty {
          Text("出口 \(outbound)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.8)).lineLimit(1).truncationMode(.middle)
        }
      }
      HStack(spacing: 14) {
        if let rule = record.rule, !rule.isEmpty {
          Text("规则 \(rule)").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1).truncationMode(.middle)
        }
        Spacer(minLength: 6)
        Text("已持续 \(nodexElapsed(record.startedAt))").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.68)).monospacedDigit()
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
  }
}
