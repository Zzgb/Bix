import AppKit
import SwiftUI

/// 首页（按用户审美重排）：状态与接管控制一行 → 实时流量 → 活跃连接列表 → 终端命令。
struct HomeView: View {
  @EnvironmentObject private var store: CoreStore

  var body: some View {
    PageScaffold(title: "首页", subtitle: "连接、流量与系统接管") {
      notices
      heroCard
      trafficCapsule
      ConnectionsSection()
    }
  }

  @ViewBuilder private var notices: some View {
    if let problem = store.problem ?? store.observationProblem {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "内核状态不可用：\(problem)", tint: .orange)
    }
    if let lastError = store.snapshot?.lastError, !lastError.isEmpty {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "内核：\(lastError)", tint: .orange)
    }
  }

  private var heroCard: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("连接").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.72))
      HStack(spacing: 12) {
        Circle().fill(statusColor).frame(width: 9, height: 9)
        VStack(alignment: .leading, spacing: 2) {
          Text(store.statusText).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
          Text(store.policyGroupText).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1)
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
            title: "TUN 模式",
            isOn: Binding(get: { store.desktopTunEnabled }, set: { store.setTun($0) }),
            disabled: !store.canToggleDesktopNetwork
          )
        }
      }
      if store.showsTerminalCommand, let terminalCommand = store.terminalCommand {
        Divider().opacity(0.4)
        VStack(alignment: .leading, spacing: 7) {
          HStack(spacing: 8) {
            Image(systemName: "terminal.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor)
            Text("终端代理命令").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.86))
            Spacer(minLength: 12)
            Button(action: { store.copyTerminalCommand() }) {
              Text("复制命令").font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复制终端代理命令")
          }
          Text("未开启 TUN 模式时，终端流量不会自动经过代理。需要让当前终端窗口走 Bix 时，执行下面这条命令；之后该终端里启动的程序流量才会按规则转发。")
            .font(.system(size: 11.5, weight: .regular))
            .foregroundStyle(.primary.opacity(0.72))
            .fixedSize(horizontal: false, vertical: true)
          Text(terminalCommand)
            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.primary.opacity(0.92))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(NodexTheme.cardBorder, lineWidth: 1))
        }
      }
    }
    .nodexCard(padding: 20)
  }

  private var connectionTotalBytes: Int64? {
    guard store.isRunning, let snapshot = store.snapshot else { return nil }
    return (snapshot.uploadTotal ?? 0) + (snapshot.downloadTotal ?? 0)
  }

  /// 流量：与上方连接胶囊等宽的细长胶囊，三组信息均匀铺满整行。
  private var trafficCapsule: some View {
    HStack(spacing: 12) {
      Text("流量").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.72))
      Rectangle().fill(NodexTheme.cardBorder).frame(width: 1, height: 12)
      HStack(spacing: 6) {
        Image(systemName: "arrow.up").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.blue)
        Text("上传").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
        Text(store.uploadRateText).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
        Text("累计 \(nodexBytes(store.isRunning ? store.snapshot?.uploadTotal : nil))").font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.68)).monospacedDigit()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Rectangle().fill(NodexTheme.cardBorder).frame(width: 1, height: 12)
      HStack(spacing: 6) {
        Image(systemName: "arrow.down").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.green)
        Text("下载").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
        Text(store.downloadRateText).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
        Text("累计 \(nodexBytes(store.isRunning ? store.snapshot?.downloadTotal : nil))").font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.68)).monospacedDigit()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Rectangle().fill(NodexTheme.cardBorder).frame(width: 1, height: 12)
      HStack(spacing: 7) {
        Text("本次连接累计流量").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
        Text(nodexBytes(connectionTotalBytes)).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
      }
      .fixedSize(horizontal: true, vertical: false)
    }
    .padding(.horizontal, 16).padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Capsule().fill(NodexTheme.cardBackground))
    .overlay(Capsule().strokeBorder(NodexTheme.cardBorder, lineWidth: 1))
    .help("上传峰值 \(store.isRunning ? nodexBytes(store.snapshot?.upPeak, suffix: "/s") : "—") · 下载峰值 \(store.isRunning ? nodexBytes(store.snapshot?.downPeak, suffix: "/s") : "—")")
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
