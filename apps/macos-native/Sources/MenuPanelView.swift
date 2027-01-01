import AppKit
import Combine
import SwiftUI

enum NodeSidePage {
  case airports
  case groups
  case nodes
}

/// 菜单面板的布局与侧栏状态。StatusBarController 订阅这些值让 NSPopover 尺寸随内容自适应。
@MainActor
final class MenuPanelLayout: ObservableObject {
  @Published var mainHeight: CGFloat = 540
  @Published var cascadeHeight: CGFloat = 420
  @Published var nodePanelOpen = false
  @Published var airportId: String?
  @Published var groupName: String?

  func toggleNodePanel(activeProfileId: String?) {
    if nodePanelOpen {
      nodePanelOpen = false
      return
    }
    airportId = activeProfileId
    groupName = nil
    nodePanelOpen = true
  }

  func closeNodePanel() { nodePanelOpen = false }
}

/// 菜单栏点开后的自绘面板：左侧是常驻主菜单，点「节点选择」时右侧滑出一列节点侧栏
/// （机场 → 策略组 → 节点），不把主菜单整页替换。面板高度由主菜单真实内容高度决定。
struct MenuPanelView: View {
  @EnvironmentObject private var store: CoreStore
  @EnvironmentObject private var prefs: DisplayPreferences
  @ObservedObject var layout: MenuPanelLayout
  let closePopover: () -> Void

  init(layout: MenuPanelLayout, closePopover: @escaping () -> Void) {
    self.layout = layout
    self.closePopover = closePopover
  }

  private var cascadeGroups: [NativeProxyGroup] {
    store.isRunning ? store.groups : store.offlineProjectedGroups
  }

  private var cascadeSelectedGroup: NativeProxyGroup? {
    if let requested = layout.groupName, let match = cascadeGroups.first(where: { $0.name == requested }) { return match }
    return cascadeGroups.first { ($0.source ?? "subscription") != "internal" && $0.name != "GLOBAL" }
      ?? cascadeGroups.first { $0.name != "GLOBAL" } ?? cascadeGroups.first
  }

  /// 三列子菜单共同高度：取三列中最多行数计算，随内容自适应，超过上限后各列内部滚动。
  private var desiredCascadeHeight: CGFloat {
    let rows = max(store.profiles.count, cascadeGroups.count, cascadeSelectedGroup?.nodeNames.count ?? 0)
    return min(max(CGFloat(rows) * 42 + 70, 220), 620)
  }

  private var cascadeSignature: String {
    "\(layout.nodePanelOpen)-\(store.profiles.count)-\(cascadeGroups.count)-\(cascadeSelectedGroup?.nodeNames.count ?? 0)-\(store.isRunning)"
  }

  private func syncCascadeHeight() {
    let next = desiredCascadeHeight.rounded()
    if layout.nodePanelOpen, abs(layout.cascadeHeight - next) > 0.5 { layout.cascadeHeight = next }
  }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      // 隐藏滚动条：系统滚动条常显时会占掉右侧一条，内容被挤向左边、左右边距不对称。
      ScrollView(.vertical, showsIndicators: false) {
        MainMenuContent(layout: layout, closePopover: closePopover)
          .frame(width: 360)
      }
      .frame(width: 360, height: layout.mainHeight)
      if layout.nodePanelOpen {
        Rectangle()
          .fill(NodexTheme.sidebarDivider)
          .frame(width: 1)
          .frame(height: layout.cascadeHeight)
        NodeCascadePanel(layout: layout, closePopover: closePopover)
          .frame(width: 552, height: layout.cascadeHeight)
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .background(VisualEffectView(material: .popover, blending: .behindWindow))
    .overlay(alignment: .top) {
      if let toast = store.toast {
        NoticeCapsule(
          symbol: store.toastIsSticky ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
          text: toast,
          tint: store.toastIsSticky ? .orange : .green,
          onDismiss: { store.dismissToast() }
        )
        .frame(maxWidth: 340)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.97), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: Color.black.opacity(0.2), radius: 12, x: 0, y: 4)
        .padding(.top, 8)
        .padding(.horizontal, 10)
        .transition(.move(edge: .top).combined(with: .opacity))
      }
    }
    .animation(.easeInOut(duration: 0.2), value: store.toast)
    .onPreferenceChange(MainMenuHeightKey.self) { height in
      guard height > 80 else { return }
      // 默认高度 = 顶部块到「复制终端代理命令」为止；其后的快捷开关与打开主窗口/退出需滚动查看。
      let clamped = min(max(height.rounded(), 200), 780)
      if abs(layout.mainHeight - clamped) > 0.5 { layout.mainHeight = clamped }
    }
    .onChange(of: cascadeSignature) { _, _ in syncCascadeHeight() }
    // 切到直连后策略组悬空：立即收起节点侧栏。
    .onChange(of: store.mode) { _, mode in
      if mode == "direct" { layout.closeNodePanel() }
    }
    .onAppear { syncCascadeHeight() }
  }
}

private struct MainMenuHeightKey: PreferenceKey {
  static var defaultValue: CGFloat = 540
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

// MARK: - 主菜单列（常驻）

private struct MainMenuContent: View {
  @EnvironmentObject private var store: CoreStore
  @EnvironmentObject private var prefs: DisplayPreferences
  @ObservedObject var layout: MenuPanelLayout
  let closePopover: () -> Void

  /// 统一间距：顶部块、胶囊与动作行之间一律 8pt（即出站模式胶囊与速率胶囊之间的间距），不再各用一套。
  private static let blockSpacing: CGFloat = 8

  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: Self.blockSpacing) {
        topBlock
        notices
        if prefs.hasAnyOverview { overviewCapsule }
        if prefs.menuConnectionsMode == "list" { connectionsCapsule }
        actionsPrefix
      }
      .padding(.horizontal, 12)
      .padding(.top, 10)
      .padding(.bottom, 10)
      .background(
        GeometryReader { proxy in
          Color.clear.preference(key: MainMenuHeightKey.self, value: proxy.size.height)
        }
      )
      actionsTail
        .padding(.horizontal, 12)
        .padding(.top, Self.blockSpacing)
        .padding(.bottom, 10)
    }
  }

  /// 顶部紧凑块：第一行 Bix + 指示灯 + 右上角启停按钮；
  /// 第二行把「出站模式」标题与三个模式选项包进同一个胶囊。
  private var topBlock: some View {
    VStack(alignment: .leading, spacing: Self.blockSpacing) {
      HStack(spacing: 8) {
        Circle().fill(statusColor).frame(width: 9, height: 9)
        Text("Bix").font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
        Spacer(minLength: 8)
        Button(action: { store.togglePower() }) {
          Text(store.powerTitle)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(store.powerEnabled ? Color.accentColor : Color.gray.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!store.powerEnabled)
        .accessibilityLabel(store.powerTitle)
      }
      HStack(spacing: 10) {
        Text("出站模式").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
        PanelModeCapsule(selected: store.mode, enabled: store.canSwitchMode) { next in store.setMode(next) }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .fill(Color(nsColor: .controlBackgroundColor))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
      )
    }
  }

  @ViewBuilder private var notices: some View {
    if let problem = store.problem ?? store.observationProblem {
      NoticeCapsule(symbol: "exclamationmark.triangle.fill", text: problem, tint: .orange)
    }
    if let error = store.snapshot?.lastError, !error.isEmpty {
      NoticeCapsule(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange)
    }
  }

  /// 顶部大胶囊：所有只读信息都在这里，使用正常字体颜色。
  private var overviewCapsule: some View {
    VStack(alignment: .leading, spacing: 8) {
      if prefs.showRates {
        InfoRow(symbol: "arrow.up.arrow.down", title: "实时速率", value: store.rateSummaryText)
      }
      if prefs.showTodayTraffic {
        InfoRow(symbol: "chart.bar.fill", title: "今日流量", value: store.todayTrafficText)
      }
      if prefs.showSubscriptionUsage {
        InfoRow(symbol: "creditcard.fill", title: "订阅流量与到期", value: store.subscriptionUsageText)
      }
      if prefs.showPolicyGroup {
        InfoRow(symbol: "slider.horizontal.3", title: "当前策略", value: store.policyGroupText)
      }
      if prefs.menuConnectionsMode == "count" {
        InfoRow(symbol: "link", title: "活跃连接数", value: store.activeConnectionsText)
      }
      if prefs.showLocalPorts {
        InfoRow(symbol: "number", title: "本地端口", value: store.localPortsText)
      }
      if prefs.showMemoryRuntime {
        InfoRow(symbol: "memorychip", title: "内存与运行时间", value: store.memoryRuntimeText)
      }
    }
    .menuCapsule()
  }

  /// 活跃连接列表：独立胶囊，列出仍在活动表里的连接（按实时速率之和从高到低取前几条，空闲的连接排在后面），
  /// 标题右侧显示与首页同源的活跃连接总数；每行显示目标域名与上传、下载速率，点击跳到首页对应连接行。
  @ViewBuilder private var connectionsCapsule: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: "link.circle.fill").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.accentColor)
        Text("活跃连接").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.82))
        // 活跃连接数紧跟标题，与首页同源同款计数徽标。
        Text("\(store.menuActiveConnectionsCount)")
          .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor).monospacedDigit()
          .padding(.horizontal, 7).padding(.vertical, 2)
          .background(Capsule().fill(Color.accentColor.opacity(0.13)))
        Spacer(minLength: 0)
      }
      if store.menuConnections.isEmpty {
        Text(store.isRunning ? (store.menuConnectionsReady ? "当前没有活跃连接" : "正在统计速率…") : "连接后显示活跃连接")
          .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.62))
      } else {
        VStack(spacing: 3) {
          ForEach(store.menuConnections) { row in
            Button {
              store.focusConnection(row.id)
              closePopover()
              NativeAppDelegate.shared?.showMainWindow()
            } label: {
              HStack(spacing: 8) {
                Text(menuConnectionTitle(row))
                  .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary)
                  .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                menuRateLabel(systemName: "arrow.up", value: store.menuConnectionRates[row.id]?.up)
                menuRateLabel(systemName: "arrow.down", value: store.menuConnectionRates[row.id]?.down)
              }
              .padding(.horizontal, 8).padding(.vertical, 5)
              .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(NodexTheme.subtleFill))
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("在首页定位这条连接")
          }
        }
      }
    }
    .menuCapsule()
    .task(id: "\(prefs.menuConnectionsCount)-\(store.isMenuPanelOpen)-\(store.isRunning)") {
      guard store.isMenuPanelOpen, store.isRunning else { return }
      // 打开面板先采一帧做基线，半秒后采第二帧算出速率，之后每秒更新一次。
      var seeded = false
      while !Task.isCancelled, store.isMenuPanelOpen, store.isRunning {
        await store.refreshMenuConnections(limit: prefs.menuConnectionsCount)
        do { try await Task.sleep(nanoseconds: seeded ? 1_000_000_000 : 500_000_000) } catch { break }
        seeded = true
      }
    }
    .onDisappear { store.clearMenuConnections() }
  }

  /// 目标 URL：优先内核给出的目标域名；拿不到域名（直连 IP 等）时只能显示地址。
  private func menuConnectionTitle(_ row: NativeConnectionRecord) -> String {
    if let host = row.destinationHost, !host.isEmpty { return host }
    if let destination = row.destination, !destination.isEmpty { return destination }
    if let address = row.destinationAddress, !address.isEmpty { return address }
    return "未知目标"
  }

  /// 上传/下载速率：箭头图标 + 数值，不写文字标签。
  private func menuRateLabel(systemName: String, value: Int64?) -> some View {
    HStack(spacing: 2) {
      Image(systemName: systemName)
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(.secondary)
      Text(value.map { nodexBytes($0, suffix: "/s") } ?? "—")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.primary.opacity(0.86))
        .monospacedDigit()
    }
  }

  /// 动作区上半：订阅与节点 / 添加规则 / 复制终端代理命令，同款胶囊包裹；三项都不可见时不渲染胶囊。
  @ViewBuilder private var actionsPrefix: some View {
    if showsAnyPrefixAction {
      VStack(spacing: 1) {
        // 直连模式不使用策略组，入口直接不显示，避免出现悬空的策略组/节点。
        if store.mode != "direct" {
          PanelActionRow(
            symbol: "sidebar.right",
            title: "订阅与节点",
            detail: store.selectionSummary,
            highlighted: layout.nodePanelOpen,
            insideCapsule: true
          ) {
            layout.toggleNodePanel(activeProfileId: store.activeProfileId)
          }
        }
        if prefs.showQuickAddRule {
          PanelActionRow(symbol: "plus.circle", title: "为当前 App 或 URL 添加规则", detail: nil, insideCapsule: true) {
            store.requestQuickAddRule()
            closePopover()
            NativeAppDelegate.shared?.showMainWindow()
          }
        }

        if prefs.showTerminalCommand, store.showsTerminalCommand {
          PanelActionRow(
            symbol: "doc.on.doc",
            title: "复制终端代理命令",
            detail: store.terminalCommand == nil ? "本地端口不可用" : "HTTP 与 SOCKS 环境变量",
            insideCapsule: true
          ) {
            store.copyTerminalCommand()
          }
        }
      }
      .menuCapsule()
    }
  }

  /// 三个动作至少有一个会显示时才渲染胶囊。
  private var showsAnyPrefixAction: Bool {
    store.mode != "direct" || prefs.showQuickAddRule || (prefs.showTerminalCommand && store.showsTerminalCommand)
  }

  /// 快捷开关里至少有一个会显示时才渲染胶囊，避免三个独立开关全关时出现空胶囊。
  private var showsAnyQuickSwitch: Bool {
    prefs.showQuickSwitches && (prefs.showSystemProxySwitch || prefs.showTunSwitch || prefs.showStartupSwitch)
  }

  /// 动作区下半：快捷开关与打开主窗口/退出，各用一个与上方同款的胶囊包裹，超出默认高度，需滚动查看。
  private var actionsTail: some View {
    VStack(spacing: Self.blockSpacing) {
      if showsAnyQuickSwitch {
        VStack(spacing: 1) {
          if prefs.showSystemProxySwitch {
            MenuSwitchRow(symbol: "network", title: "系统代理",
              isOn: Binding(get: { store.desktopSystemProxyEnabled }, set: { store.setSystemProxy($0) }),
              disabled: !store.canToggleDesktopNetwork || store.busy)
          }
          if prefs.showTunSwitch {
            MenuSwitchRow(symbol: "shield.lefthalf.filled", title: "TUN 模式",
              isOn: Binding(get: { store.desktopTunEnabled }, set: { store.setTun($0) }),
              disabled: !store.canToggleDesktopNetwork || store.busy)
          }
          if prefs.showStartupSwitch {
            MenuSwitchRow(symbol: "power", title: "自启动",
              isOn: Binding(get: { store.startupEnabled }, set: { store.setStartup($0) }),
              disabled: store.busy)
          }
        }
        .menuCapsule()
      }

      VStack(spacing: 1) {
        PanelActionRow(symbol: "macwindow", title: "打开主窗口", detail: nil, insideCapsule: true) {
          closePopover()
          NativeAppDelegate.shared?.showMainWindow()
        }
        PanelActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "退出 Bix", detail: nil, insideCapsule: true) {
          NSApp.terminate(nil)
        }
      }
      .menuCapsule()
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

private struct MenuSwitchRow: View {
  let symbol: String
  let title: String
  @Binding var isOn: Bool
  var disabled = false

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.accentColor).frame(width: 18)
      Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
      Spacer()
      Toggle("", isOn: $isOn)
        .labelsHidden().toggleStyle(.switch).controlSize(.small)
        .disabled(disabled)
        .accessibilityLabel(title)
    }
    .padding(.vertical, 6)
  }
}

// MARK: - 三列并排节点级联（订阅 → 策略组 → 节点）

private struct NodeCascadePanel: View {
  @EnvironmentObject private var store: CoreStore
  @ObservedObject var layout: MenuPanelLayout
  let closePopover: () -> Void

  private var groups: [NativeProxyGroup] {
    store.isRunning ? store.groups : store.offlineProjectedGroups
  }

  private var activeAirportId: String { layout.airportId ?? store.activeProfileId ?? "" }
  private var isCurrent: Bool { store.activeProfileId == activeAirportId }
  private var readyLive: Bool { isCurrent && store.isRunning && !store.isChanging && !store.busy }
  private var readyOffline: Bool { isCurrent && !store.isRunning && !store.isChanging && !store.busy }
  private var ready: Bool { readyLive || readyOffline }

  private var selectedGroup: NativeProxyGroup? {
    if let requested = layout.groupName, let match = groups.first(where: { $0.name == requested }) { return match }
    return groups.first { ($0.source ?? "subscription") != "internal" && $0.name != "GLOBAL" }
      ?? groups.first { $0.name != "GLOBAL" } ?? groups.first
  }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      subscriptionColumn
      Rectangle().fill(NodexTheme.sidebarDivider).frame(width: 1)
      groupColumn
      Rectangle().fill(NodexTheme.sidebarDivider).frame(width: 1)
      nodeColumn
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    // 不铺自己的底色：直接复用外层面板的毛玻璃 VisualEffectView(.popover)。
    .onAppear { if !store.isRunning { store.ensureOfflinePreview() } }
  }

  // 第一列：订阅
  private var subscriptionColumn: some View {
    CascadeColumn(title: "订阅", count: "\(store.profiles.count)") {
      if store.profiles.isEmpty {
        CascadeEmpty(text: "尚未导入订阅")
      } else {
        LazyVStack(spacing: 3) {
          ForEach(store.profiles) { profile in
            CascadeRow(
              title: profile.name,
              detail: profile.id == store.activeProfileId ? "当前订阅" : nil,
              selected: profile.id == activeAirportId,
              showsChevron: true
            ) {
              layout.airportId = profile.id
              layout.groupName = nil
              if profile.id != store.activeProfileId {
                store.activateProfile(profile.id)
              }
            }
          }
        }
        .padding(6)
      }
    }
    .frame(width: 152)
  }

  // 第二列：策略组
  private var groupColumn: some View {
    CascadeColumn(title: "策略组", count: ready ? "\(groups.count)" : nil) {
      if ready {
        if groups.isEmpty {
          CascadeEmpty(text: store.isRunning ? "没有可用策略组" : "暂无本地预览")
        } else {
          LazyVStack(spacing: 3) {
            ForEach(groups) { group in
              CascadeRow(
                title: group.name,
                detail: group.displayedNow.isEmpty ? "自动选择" : group.displayedNow,
                selected: group.name == selectedGroup?.name,
                showsChevron: true
              ) {
                layout.groupName = group.name
              }
            }
          }
          .padding(6)
        }
      } else if isCurrent, store.state == "error" {
        CascadeFailure(message: store.toast ?? "加载失败") { store.activateProfile(activeAirportId) }
      } else {
        CascadeLoading(text: "正在加载策略组…")
      }
    }
    .frame(width: 180)
  }

  // 第三列：节点
  private var nodeColumn: some View {
    CascadeColumn(title: "节点", count: ready ? "\(selectedGroup?.nodeNames.count ?? 0)" : nil) {
      if ready, let group = selectedGroup {
        if group.nodeNames.isEmpty {
          CascadeEmpty(text: readyOffline ? "外置节点需连接后获取" : "此策略组没有可选节点")
        } else {
          VStack(spacing: 4) {
            HStack(spacing: 6) {
              Button("节点测速（全部）") { store.testAllNodeLatencies() }
                .buttonStyle(.bordered).controlSize(.mini)
                .disabled(!store.isRunning || store.latencyBatchRunning)
              Spacer(minLength: 2)
              if store.latencyBatchRunning {
                Text("\(store.latencyBatchDone)/\(store.latencyBatchTotal)")
                  .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.72)).monospacedDigit()
              } else if !store.isRunning {
                Text("连接后可测速").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.primary.opacity(0.62))
              }
            }
            .padding(.horizontal, 8).padding(.top, 6)
            let protocolByName = store.nodeProtocolsByName()
            LazyVStack(spacing: 3) {
              ForEach(group.nodeNames, id: \.self) { name in
                CascadeRow(
                  title: name,
                  detail: nodeDetail(for: name, group: group, readyOffline: readyOffline, protocols: protocolByName),
                  selected: name == group.displayedNow,
                  showsChevron: false,
                  latency: store.latencyState(for: name)
                ) {
                  if store.isRunning {
                    store.selectNode(group: group.name, node: name)
                  } else {
                    store.selectOfflineNode(group: group.name, node: name)
                  }
                  // 选择后保持菜单打开，等用户自行关闭；关闭面板时再收起三级侧栏。
                }
              }
            }
            .padding(6)
          }
        }
      } else if isCurrent, store.state == "error" {
        CascadeFailure(message: store.toast ?? "加载失败", retry: nil)
      } else {
        CascadeLoading(text: "正在加载节点…")
      }
    }
    .frame(width: 218)
  }

  private func nodeDetail(for name: String, group: NativeProxyGroup, readyOffline: Bool, protocols: [String: String]) -> String? {
    var parts: [String] = []
    if let protocolLabel = nodexProtocolLabel(protocols[name]) { parts.append(protocolLabel) }
    if name == group.displayedNow { parts.append(readyOffline ? "当前预选" : "当前节点") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

private struct CascadeColumn<Content: View>: View {
  let title: String
  let count: String?
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
        if let count {
          Text(count).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.primary.opacity(0.68)).monospacedDigit()
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      Divider().opacity(0.4)
      ScrollView {
        content()
          .frame(maxWidth: .infinity, alignment: .topLeading)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

private struct CascadeRow: View {
  let title: String
  let detail: String?
  let selected: Bool
  let showsChevron: Bool
  var latency: NodeLatencyState? = nil
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.system(size: 12.5, weight: selected ? .semibold : .medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
          if let detail, !detail.isEmpty {
            Text(detail).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1).truncationMode(.middle)
          }
        }
        Spacer(minLength: 4)
        if let latency {
          NodeLatencyBadge(state: latency, compact: true).frame(minWidth: 46, alignment: .trailing)
        }
        if selected {
          Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(Color.accentColor)
        } else if showsChevron {
          Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.42))
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04))
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct CascadeEmpty: View {
  let text: String
  var body: some View {
    Text(text).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.74))
      .multilineTextAlignment(.center).padding(.horizontal, 12).padding(.vertical, 20).frame(maxWidth: .infinity)
  }
}

private struct CascadeLoading: View {
  let text: String
  var body: some View {
    VStack(spacing: 8) {
      ProgressView().controlSize(.small)
      Text(text).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.78))
    }
    .padding(20).frame(maxWidth: .infinity)
  }
}

private struct CascadeFailure: View {
  let message: String
  let retry: (() -> Void)?
  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18)).foregroundStyle(.orange)
      Text(message).font(.system(size: 11.5)).foregroundStyle(.primary).multilineTextAlignment(.center).lineLimit(4)
      if let retry { Button("重试") { retry() }.buttonStyle(.bordered).controlSize(.small) }
    }
    .padding(14).frame(maxWidth: .infinity)
  }
}

// MARK: - 面板通用组件

/// 菜单面板统一的胶囊外观：圆角 22、controlBackgroundColor 底、细描边，概览/活跃连接/快捷开关/窗口与退出共用。
private struct MenuCapsuleStyle: ViewModifier {
  func body(content: Content) -> some View {
    content
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .fill(Color(nsColor: .controlBackgroundColor))
          .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
              .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
          )
      )
  }
}

private extension View {
  func menuCapsule() -> some View { modifier(MenuCapsuleStyle()) }
}

private struct InfoRow: View {
  let symbol: String
  let title: String
  let value: String

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: symbol)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.accentColor)
        .frame(width: 16)
      Text(title)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.primary)
        .frame(width: 92, alignment: .leading)
      Spacer(minLength: 8)
      Text(value)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.primary)
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
    .frame(height: 20)
    .accessibilityElement(children: .combine)
  }
}

private struct NoticeCapsule: View {
  let symbol: String
  let text: String
  let tint: Color
  var onDismiss: (() -> Void)? = nil

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
      Text(text).font(.system(size: 12)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if let onDismiss {
        Button(action: onDismiss) {
          Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.primary.opacity(0.75))
            .frame(width: 20, height: 20).background(Color.primary.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭提示")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.28), lineWidth: 1))
  }
}

private struct PanelActionRow: View {
  let symbol: String
  let title: String
  let detail: String?
  var highlighted = false
  /// 放在胶囊内时不再画自己的行背景和内边距，由外层胶囊统一提供容器。
  var insideCapsule = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: symbol)
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Color.accentColor)
          .frame(width: 18)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
          if let detail, !detail.isEmpty {
            Text(detail)
              .font(.system(size: 11))
              .foregroundStyle(.primary.opacity(0.78))
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        Spacer(minLength: 6)
        Image(systemName: "chevron.right")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.primary.opacity(0.45))
      }
      .padding(.horizontal, insideCapsule ? 0 : 8)
      .padding(.vertical, insideCapsule ? 6 : 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(highlighted ? Color.accentColor.opacity(0.14) : (insideCapsule ? Color.clear : Color.primary.opacity(0.045)))
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(highlighted ? .isSelected : [])
  }
}

private struct ModeCapsuleItem: Identifiable {
  let value: String
  let title: String
  var id: String { value }
  static let all = [ModeCapsuleItem(value: "rule", title: "规则"), ModeCapsuleItem(value: "global", title: "全局"), ModeCapsuleItem(value: "direct", title: "直连")]
}

private struct PanelModeCapsule: View {
  let selected: String
  let enabled: Bool
  let action: (String) -> Void

  var body: some View {
    HStack(spacing: 2) {
      ForEach(ModeCapsuleItem.all, id: \.value) { item in
        Button(action: { if enabled, selected != item.value { action(item.value) } }) {
          Text(item.title)
            .font(.system(size: 12, weight: selected == item.value ? .semibold : .medium))
            .foregroundStyle(selected == item.value ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
              Capsule().fill(selected == item.value ? Color.accentColor : Color.clear)
            )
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

private struct PanelSelectRow: View {
  let title: String
  let detail: String?
  let selected: Bool
  let trailing: String?
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 9) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
          if let detail, !detail.isEmpty {
            Text(detail).font(.system(size: 10.5)).foregroundStyle(.primary.opacity(0.76)).lineLimit(1).truncationMode(.middle)
          }
        }
        Spacer(minLength: 6)
        if let trailing {
          Text(trailing).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.primary.opacity(0.78)).lineLimit(1)
        }
        if selected {
          Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(Color.accentColor)
        } else {
          Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.4))
        }
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 7)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.045))
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

private struct SideEmptyState: View {
  let symbol: String
  let text: String

  var body: some View {
    VStack(spacing: 10) {
      Image(systemName: symbol).font(.system(size: 24, weight: .light)).foregroundStyle(.primary.opacity(0.6))
      Text(text).font(.system(size: 12.5)).foregroundStyle(.primary).multilineTextAlignment(.center)
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct SideFailureState: View {
  let message: String
  let onBack: () -> Void
  let retry: (() -> Void)?

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 22)).foregroundStyle(.orange)
      Text(message).font(.system(size: 12)).foregroundStyle(.primary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        if let retry { Button("重试") { retry() }.buttonStyle(.borderedProminent).controlSize(.small) }
        Button("返回") { onBack() }.buttonStyle(.bordered).controlSize(.small)
      }
    }
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
