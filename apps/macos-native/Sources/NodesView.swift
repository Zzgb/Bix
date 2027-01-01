import AppKit
import SwiftUI

struct NodesView: View {
  @EnvironmentObject private var store: CoreStore
  @EnvironmentObject private var navigation: AppNavigation
  @StateObject private var model = NodesViewModel()

  /// 运行中显示内核实时拓扑；未连接时显示原生解析出的离线预览。
  private var displayedGroups: [NativeProxyGroup] {
    store.isRunning ? store.groups : store.offlineProjectedGroups
  }

  private var defaultDisplayedGroup: NativeProxyGroup? {
    displayedGroups.first { ($0.source ?? "subscription") != "internal" && $0.name != "GLOBAL" }
      ?? displayedGroups.first { $0.name != "GLOBAL" }
      ?? displayedGroups.first
  }

  private var activeGroup: NativeProxyGroup? {
    if let selected = model.selectedGroupName, let group = displayedGroups.first(where: { $0.name == selected }) {
      return group
    }
    return defaultDisplayedGroup
  }

  var body: some View {
    PageScaffold(title: "节点") {
      notices
      airportCard
      if store.mode == "direct" {
        directModeNotice
      } else if store.busy || store.isChanging {
        loadingCard
      } else if let group = activeGroup {
        if !store.isRunning { offlineBanner }
        groupCard(group: group)
        nodeGrid(group: group)
      } else if !store.isRunning {
        disconnectedCard
      } else {
        NodexNotice(symbol: "rectangle.stack", text: "当前配置没有可用的策略组。", tint: .secondary)
      }
    }
    .task(id: "\(store.activeProfileId ?? "")-\(store.isRunning)") {
      guard !store.isRunning else { return }
      await Task.yield()
      store.ensureOfflinePreview()
    }
    .sheet(isPresented: $model.showingChains) {
      ProxyChainsManagerView(onClose: { model.showingChains = false })
        .environmentObject(store)
    }
  }

  private var offlineBanner: some View {
    NodexNotice(
      symbol: "eye.fill",
      text: store.offlineProviderPending
        ? "未连接 · 本地预览，选中的节点将在连接后生效；外置 provider 节点需连接后获取。"
        : "未连接 · 本地预览，选中的节点将在连接后生效。",
      tint: .accentColor
    )
  }

  @ViewBuilder private var notices: some View {
    if let problem = store.problem ?? store.observationProblem {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "内核状态不可用：\(problem)", tint: .orange)
    }
    if let error = store.snapshot?.lastError, !error.isEmpty {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "内核：\(error)", tint: .orange)
    }
  }

  private var airportCard: some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: "tray.full.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.accentColor)
      VStack(alignment: .leading, spacing: 2) {
        Text("当前订阅").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.68))
        Text(store.profiles.isEmpty ? "尚未导入订阅" : store.airportName)
          .font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
      }
      Spacer(minLength: 12)
      Button("配置链式节点") { model.showingChains = true }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(store.activeProfile == nil)
    }
    .nodexCard()
  }

  private var loadingCard: some View {
    HStack(spacing: 10) {
      ProgressView().controlSize(.small)
      Text(store.statusText).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
      Spacer()
    }
    .nodexCard()
  }

  /// 直连模式不使用策略组：不展示悬空的策略组/节点，也不允许选节点。
  private var directModeNotice: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: "arrow.right.circle")
        .font(.system(size: 20, weight: .regular))
        .foregroundStyle(Color.accentColor)
      VStack(alignment: .leading, spacing: 4) {
        Text("当前为直连模式").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Text("直连模式下所有流量直接出站，不使用策略组与节点，因此这里不能切换节点。请先在首页或菜单栏切换到规则或全局模式。")
          .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.8))
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .nodexCard()
  }

  private var disconnectedCard: some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: "bolt.horizontal.circle")
        .font(.system(size: 22, weight: .regular))
        .foregroundStyle(Color.accentColor)
      VStack(alignment: .leading, spacing: 3) {
        Text("尚未连接").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Text("当前订阅暂无可预览的节点，连接后可查看并切换。")
          .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.8))
      }
      Spacer()
      Button(store.powerTitle) { store.togglePower() }
        .buttonStyle(.borderedProminent)
        .disabled(!store.powerEnabled)
      Button("回到首页") { navigation.page = .home }
        .buttonStyle(.bordered)
    }
    .nodexCard()
  }

  private func groupCard(group: NativeProxyGroup) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        NodexSectionTitle("策略组")
        Spacer()
        Text("\(displayedGroups.count) 个策略组").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.78))
      }
      FlowChips(items: displayedGroups.map { ChipItem(id: $0.name, label: "\($0.name) · \($0.displayedNow.isEmpty ? "自动选择" : $0.displayedNow)") }, selectedId: group.name) { name in
        model.selectedGroupName = name
      }
    }
    .nodexCard()
  }

  private func nodeGrid(group: NativeProxyGroup) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          NodexSectionTitle("节点")
          Spacer()
          Button(store.latencyBatchRunning ? "测速中 \(store.latencyBatchDone)/\(store.latencyBatchTotal)" : "测速本组") {
            store.testNodeLatencies(names: group.nodeNames)
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .disabled(store.latencyBatchRunning)
          Button("测速全部") { store.testAllNodeLatencies() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.latencyBatchRunning)
          if store.latencyBatchRunning { ProgressView().controlSize(.mini) }
        }
        Text("当前：\(group.displayedNow) · 共 \(group.nodeNames.count) 个节点")
          .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1).truncationMode(.middle)
      }
      if group.nodeNames.isEmpty {
        Text("这个策略组没有可手动选择的节点。")
          .font(.system(size: 12)).foregroundStyle(.primary.opacity(0.8))
      } else {
        let protocolByName = store.nodeProtocolsByName()
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 178, maximum: .infinity), spacing: 10)], spacing: 10) {
          ForEach(group.nodeNames, id: \.self) { name in
            NodeCard(name: name, protocolType: protocolByName[name], selected: name == group.displayedNow, latencyState: store.latencyState(for: name), busy: store.busy) {
              if store.isRunning {
                store.selectNode(group: group.name, node: name)
              } else {
                store.selectOfflineNode(group: group.name, node: name)
              }
            }
          }
        }
        if store.busy {
          Text("正在应用节点选择…").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.78))
        }
      }
    }
    .nodexCard()
  }
}

@MainActor
private final class NodesViewModel: ObservableObject {
  @Published var selectedGroupName: String?
  @Published var showingChains = false
}

private struct ChipItem: Identifiable {
  let id: String
  let label: String
}

private struct FlowChips: View {
  let items: [ChipItem]
  let selectedId: String?
  let onSelect: (String) -> Void

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: .infinity), spacing: 8)], alignment: .leading, spacing: 8) {
      ForEach(items, id: \.id) { item in
        ChipButton(label: item.label, selected: item.id == selectedId) { onSelect(item.id) }
      }
    }
  }
}

private struct ChipButton: View {
  let label: String
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if selected {
          Image(systemName: "checkmark.circle.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor)
        }
        Text(label)
          .font(.system(size: 12, weight: selected ? .semibold : .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.045))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

private struct NodeCard: View {
  let name: String
  let protocolType: String?
  let selected: Bool
  let latencyState: NodeLatencyState
  let busy: Bool
  let action: () -> Void

  private var protocolLabel: String? { nodexProtocolLabel(protocolType) }

  var body: some View {
    Button(action: action) {
      HStack(alignment: .center, spacing: 10) {
        VStack(alignment: .leading, spacing: 4) {
          Text(name)
            .font(.system(size: 13, weight: selected ? .semibold : .medium))
            .foregroundStyle(.primary)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
          HStack(spacing: 6) {
            if let protocolLabel {
              Text(protocolLabel)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.72))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            if selected {
              Text("当前所选").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.accentColor)
            }
          }
        }
        Spacer(minLength: 4)
        VStack(alignment: .trailing, spacing: 5) {
          NodeLatencyBadge(state: latencyState)
          if selected {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(Color.accentColor)
          }
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.04))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(selected ? Color.accentColor.opacity(0.78) : Color.primary.opacity(0.08), lineWidth: 1)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(busy)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
