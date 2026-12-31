import AppKit
import SwiftUI

/// 首页（按用户审美重排）：状态与接管控制一行 → 实时流量 → 活跃连接列表 → 终端命令。
struct HomeView: View {
  @EnvironmentObject private var store: CoreStore

  var body: some View {
    PageScaffold(title: "首页", subtitle: "连接、流量与系统接管") {
      notices
      heroCard
      trafficRow
      ConnectionsSection()
    }
  }

  @ViewBuilder private var notices: some View {
    if let toast = store.toast {
      NodexNotice(symbol: store.toastIsSticky ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", text: toast, tint: store.toastIsSticky ? .orange : .green, onDismiss: { store.dismissToast() })
    }
    if let problem = store.problem ?? store.observationProblem {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "内核状态不可用：\(problem)", tint: .orange)
    }
    if let lastError = store.snapshot?.lastError, !lastError.isEmpty {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "内核：\(lastError)", tint: .orange)
    }
  }

  private var heroCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Circle().fill(statusColor).frame(width: 9, height: 9)
        VStack(alignment: .leading, spacing: 2) {
          Text(store.statusText).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
          Text(store.airportName).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1)
        }
        Spacer(minLength: 12)
        Button(action: { store.togglePower() }) {
          Text(store.powerTitle).font(.system(size: 14, weight: .semibold)).frame(minWidth: 72)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!store.powerEnabled)
      }

      Divider().opacity(0.4)

      // 出站模式与两个系统接管开关放在同一行，左右分区。
      HStack(alignment: .center, spacing: 16) {
        VStack(alignment: .leading, spacing: 6) {
          Text("出站模式").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
          HomeModeCapsule(selected: store.mode, enabled: store.canSwitchMode) { next in store.setMode(next) }
            .frame(width: 212)
        }
        Spacer(minLength: 12)
        HStack(spacing: 18) {
          CompactDesktopSwitch(
            title: "系统代理",
            isOn: Binding(get: { store.desktopSystemProxyEnabled }, set: { store.setSystemProxy($0) }),
            disabled: !store.canToggleDesktopNetwork
          )
          CompactDesktopSwitch(
            title: "虚拟网卡",
            isOn: Binding(get: { store.desktopTunEnabled }, set: { store.setTun($0) }),
            disabled: !store.canToggleDesktopNetwork
          )
        }
      }
    }
    .nodexCard(padding: 20)
  }

  private var trafficRow: some View {
    HStack(spacing: 14) {
      TrafficTile(title: "上传", symbol: "arrow.up", rate: store.uploadRateText,
                  total: store.isRunning ? nodexBytes(store.snapshot?.uploadTotal) : "—",
                  peak: store.isRunning ? nodexBytes(store.snapshot?.upPeak, suffix: "/s") : "—", tint: .blue)
      TrafficTile(title: "下载", symbol: "arrow.down", rate: store.downloadRateText,
                  total: store.isRunning ? nodexBytes(store.snapshot?.downloadTotal) : "—",
                  peak: store.isRunning ? nodexBytes(store.snapshot?.downPeak, suffix: "/s") : "—", tint: .green)
    }
  }

  private var statusColor: Color {
    if store.busy || store.isChanging { return .orange }
    switch store.state {
    case "running": return .green
    case "error": return .red
    default: return .secondary
    }
  }
}

private struct HomeModeItem: Identifiable {
  let value: String
  let title: String
  var id: String { value }
  static let all = [HomeModeItem(value: "rule", title: "规则"), HomeModeItem(value: "global", title: "全局"), HomeModeItem(value: "direct", title: "直连")]
}

private struct HomeModeCapsule: View {
  let selected: String
  let enabled: Bool
  let action: (String) -> Void

  var body: some View {
    HStack(spacing: 2) {
      ForEach(HomeModeItem.all) { item in
        Button(action: { if enabled, selected != item.value { action(item.value) } }) {
          Text(item.title)
            .font(.system(size: 12, weight: selected == item.value ? .semibold : .medium))
            .foregroundStyle(selected == item.value ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(Capsule().fill(selected == item.value ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected == item.value ? .isSelected : [])
      }
    }
    .padding(3)
    .background(Capsule().fill(Color.primary.opacity(0.065)))
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
    .opacity(enabled ? 1 : 0.6)
  }
}

private struct CompactDesktopSwitch: View {
  let title: String
  @Binding var isOn: Bool
  let disabled: Bool

  var body: some View {
    HStack(spacing: 7) {
      Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary)
      Toggle("", isOn: $isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(disabled)
        .accessibilityLabel(title)
    }
  }
}

private struct TrafficTile: View {
  let title: String
  let symbol: String
  let rate: String
  let total: String
  let peak: String
  let tint: Color

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(tint)
        Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary.opacity(0.76))
        Spacer()
        Text("峰值 \(peak)").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.68)).monospacedDigit()
      }
      Text(rate)
        .font(.system(size: 29, weight: .semibold, design: .rounded))
        .foregroundStyle(.primary)
        .monospacedDigit()
        .contentTransition(.numericText())
      Text("累计 \(total)").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.72)).monospacedDigit()
    }
    .nodexCard(padding: 18)
  }
}
