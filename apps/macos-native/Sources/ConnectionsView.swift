import SwiftUI

/// 首页内嵌的活跃连接区块：连接后实时刷新；离开首页/隐藏窗口时释放连接明细缓存。
struct ConnectionsSection: View {
  @EnvironmentObject private var store: CoreStore

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        NodexSectionTitle("活跃连接")
        Spacer()
        if store.isRunning {
          Text("共 \(store.connectionsActiveCount) 条 · 每页 \(store.connectionsPageSize) 条").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.72)).monospacedDigit()
        }
      }
      if !store.isRunning {
        HStack(spacing: 12) {
          Image(systemName: "link").font(.system(size: 20, weight: .medium)).foregroundStyle(Color.accentColor)
          VStack(alignment: .leading, spacing: 3) {
            Text("连接后这里会实时显示活跃连接").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
            Text("包含目标、归属进程、命中规则、出口策略与实时流量").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.72))
          }
          Spacer(minLength: 0)
        }
        .nodexCard(padding: 16)
      } else {
        if let error = store.connectionsError {
          NodexNotice(symbol: "exclamationmark.triangle.fill", text: "读取连接失败：\(error)", tint: .orange)
        }
        summaryCard
        if store.connections.isEmpty {
          Text("当前没有活跃连接。").font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.76))
        } else {
          connectionsContainer
        }
      }
    }
    .onDisappear { store.clearConnectionsCache() }
    .task(id: "\(store.isRunning)-\(store.isInteractive)") {
      guard store.isInteractive, store.isRunning else { return }
      while !Task.isCancelled, store.isInteractive, store.isRunning {
        await store.refreshConnections()
        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { break }
      }
    }
  }

  private var connectionsContainer: some View {
    VStack(spacing: 0) {
      ForEach(Array(store.connections.enumerated()), id: \.element.id) { index, row in
        ConnectionRow(record: row, busy: store.busy) { store.closeConnection(row.id) }
        if index < store.connections.count - 1 {
          Divider().opacity(0.35).padding(.horizontal, 14)
        }
      }
      if store.connectionsPageCount > 1 {
        Divider().opacity(0.45)
        HStack(spacing: 10) {
          let start = store.connectionsPage * store.connectionsPageSize + 1
          let end = min(store.connectionsMatchedCount, start + store.connectionsPageSize - 1)
          Text("第 \(start)–\(end) 条，共 \(store.connectionsMatchedCount) 条").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.74)).monospacedDigit()
          Spacer()
          Button("上一页") { store.setConnectionsPage(store.connectionsPage - 1) }
            .buttonStyle(.bordered).controlSize(.small).disabled(store.connectionsPage <= 0)
          Text("第 \(store.connectionsPage + 1) / \(store.connectionsPageCount) 页").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
          Button("下一页") { store.setConnectionsPage(store.connectionsPage + 1) }
            .buttonStyle(.bordered).controlSize(.small).disabled(store.connectionsPage >= store.connectionsPageCount - 1)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
      }
    }
    .nodexCard(padding: 0)
  }

  private var summaryCard: some View {
    HStack(spacing: 24) {
      SummaryMetric(title: "活跃连接", value: "\(store.connectionsActiveCount)")
      SummaryMetric(title: "本次连接累计上传", value: nodexBytes(store.snapshot?.uploadTotal))
      SummaryMetric(title: "本次连接累计下载", value: nodexBytes(store.snapshot?.downloadTotal))
      Spacer()
    }
    .nodexCard()
  }
}

private struct SummaryMetric: View {
  let title: String
  let value: String

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.72))
      Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(.primary).monospacedDigit()
    }
  }
}

private struct ConnectionRow: View {
  let record: NativeConnectionRecord
  let busy: Bool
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
