import AppKit
import Combine
import SwiftUI

enum AppPage: String, CaseIterable, Identifiable {
  case home
  case nodes
  case profiles
  case rules
  case logsStats
  case settings

  var id: String { rawValue }

  var title: String {
    switch self {
    case .home: return "首页"
    case .nodes: return "节点"
    case .profiles: return "订阅"
    case .rules: return "规则"
    case .logsStats: return "日志与统计"
    case .settings: return "设置"
    }
  }

  var symbol: String {
    switch self {
    case .home: return "house.fill"
    case .nodes: return "network"
    case .profiles: return "square.stack.fill"
    case .rules: return "list.bullet"
    case .logsStats: return "chart.bar.fill"
    case .settings: return "gearshape.fill"
    }
  }
}

@MainActor
final class AppNavigation: ObservableObject {
  @Published var page: AppPage = .home
}

/// 主窗口：左侧毛玻璃导航列表 + 右侧内容页。两列都从窗口最顶端铺满，
/// 系统红绿灯直接浮在左侧毛玻璃上方，顶部不放任何品牌名称。
struct RootView: View {
  @StateObject private var navigation = AppNavigation()
  @EnvironmentObject private var store: CoreStore

  var body: some View {
    HStack(spacing: 0) {
      SidebarView()
        .environmentObject(navigation)
        .frame(width: 220)
      Group {
        switch navigation.page {
        case .home: HomeView()
        case .nodes: NodesView()
        case .profiles: ProfilesView()
        case .rules: RulesView()
        case .logsStats: LogsStatisticsView()
        case .settings: SettingsView()
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(NodexTheme.contentBackground)
      .overlay(alignment: .leading) {
        // 发丝分隔线画在不透明的右侧内容底色之上，绝不挖空窗口；两列实际像素无缝相接。
        Rectangle().fill(NodexTheme.sidebarDivider).frame(width: 1)
      }
      .environmentObject(navigation)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .ignoresSafeArea(.container, edges: [.top, .bottom])
    .onChange(of: store.focusedConnectionToken) { _, _ in
      // 菜单里点了某条连接：先切回首页，连接区出现后自行定位高亮。
      navigation.page = .home
    }
    .overlay(alignment: .top) {
      if let toast = store.toast {
        NodexNotice(
          symbol: store.toastIsSticky ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
          text: toast,
          tint: store.toastIsSticky ? .orange : .green,
          onDismiss: { store.dismissToast() }
        )
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 5)
        .padding(.top, 16)
        .padding(.horizontal, 24)
        .transition(.move(edge: .top).combined(with: .opacity))
      }
    }
    .animation(.easeInOut(duration: 0.2), value: store.toast)
    .onReceive(NotificationCenter.default.publisher(for: .nodexOpenRules)) { _ in
      navigation.page = .rules
    }
    .onReceive(NotificationCenter.default.publisher(for: .nodexOpenSettings)) { _ in
      navigation.page = .settings
    }
  }
}

/// 真正的 AppKit 毛玻璃材质，自动随系统外观与桌面壁纸变化。
struct VisualEffectView: NSViewRepresentable {
  let material: NSVisualEffectView.Material
  let blending: NSVisualEffectView.BlendingMode

  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = material
    view.blendingMode = blending
    view.state = .active
    view.isEmphasized = false
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    view.material = material
    view.blendingMode = blending
    view.state = .active
  }
}

private struct SidebarView: View {
  @EnvironmentObject private var navigation: AppNavigation
  @EnvironmentObject private var store: CoreStore

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // 顶部先留给系统红绿灯独立一行；其下才是侧栏自己的 logo + 名称。
      HStack(spacing: 9) {
        Image(nsImage: MenuBarIcon.image)
          .renderingMode(.template)
          .resizable()
          .interpolation(.high)
          .frame(width: 24, height: 24)
          .foregroundStyle(.primary)
        Text("Bix")
          .font(.system(size: 21, weight: .bold, design: .rounded))
          .foregroundStyle(.primary)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 18)
      .padding(.top, 46)
      .padding(.bottom, 20)

      VStack(spacing: 4) {
        ForEach(AppPage.allCases) { page in
          SidebarRow(page: page, selected: navigation.page == page) {
            navigation.page = page
          }
        }
      }
      .padding(.horizontal, 10)

      Spacer(minLength: 12)

      sidebarFooter
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(
      VisualEffectView(material: .sidebar, blending: .behindWindow)
        .ignoresSafeArea(.container, edges: [.top, .bottom])
    )
  }

  private var sidebarFooter: some View {
    VStack(alignment: .leading, spacing: 10) {
      Rectangle().fill(NodexTheme.sidebarDivider).frame(height: 1)
      HStack(spacing: 9) {
        Circle().fill(statusColor).frame(width: 8, height: 8)
        VStack(alignment: .leading, spacing: 2) {
          Text(store.statusText)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
          Text(store.airportName)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.primary.opacity(0.76))
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 18)
      .padding(.bottom, 18)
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

private struct SidebarRow: View {
  let page: AppPage
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: page.symbol)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.82))
          .frame(width: 20)
        Text(page.title)
          .font(.system(size: 13, weight: selected ? .semibold : .medium))
          .foregroundStyle(.primary)
        Spacer()
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 9)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 9, style: .continuous)
          .fill(selected ? Color.accentColor.opacity(0.19) : Color.clear)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// 外观应用：nil 跟随系统；浅色/深色立即作用于窗口、毛玻璃侧栏与菜单面板。
@MainActor
enum NodexAppearance {
  static func apply(_ mode: String) {
    switch mode {
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: NSApp.appearance = nil
    }
  }
}

// MARK: - 主题与通用组件

enum NodexTheme {
  static let pagePadding: CGFloat = 30
  static let cardRadius: CGFloat = 16
  static let sectionSpacing: CGFloat = 20

  private static func isDark(_ appearance: NSAppearance) -> Bool {
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
  }

  /// 右侧内容区使用与左侧毛玻璃区分开的实色底，卡片在其上有清晰层级。
  static let contentBackground = Color(nsColor: NSColor(name: nil) { appearance in
    isDark(appearance)
      ? NSColor(srgbRed: 0.098, green: 0.106, blue: 0.125, alpha: 1)
      : NSColor(srgbRed: 0.930, green: 0.938, blue: 0.952, alpha: 1)
  })

  static let cardBackground = Color(nsColor: NSColor(name: nil) { appearance in
    isDark(appearance)
      ? NSColor(srgbRed: 0.145, green: 0.156, blue: 0.184, alpha: 1)
      : NSColor.white
  })

  static let cardBorder = Color(nsColor: NSColor(name: nil) { appearance in
    isDark(appearance)
      ? NSColor(calibratedWhite: 1, alpha: 0.11)
      : NSColor(calibratedWhite: 0, alpha: 0.09)
  })

  static let sidebarDivider = Color(nsColor: NSColor(name: nil) { appearance in
    isDark(appearance)
      ? NSColor(calibratedWhite: 1, alpha: 0.10)
      : NSColor(calibratedWhite: 0, alpha: 0.10)
  })

  static let subtleFill = Color(nsColor: NSColor(name: nil) { appearance in
    isDark(appearance)
      ? NSColor(calibratedWhite: 1, alpha: 0.07)
      : NSColor(calibratedWhite: 0, alpha: 0.045)
  })
}

/// 统一的页面骨架：大标题 + 说明文字 + 可滚动内容。顶部留白为隐藏标题栏区域让路。
private struct PageScrollKey: EnvironmentKey {
  static let defaultValue: (String) -> Void = { _ in }
}

extension EnvironmentValues {
  /// 页面内滚动到指定 id（由 PageScaffold 注入）。
  var pageScrollTo: (String) -> Void {
    get { self[PageScrollKey.self] }
    set { self[PageScrollKey.self] = newValue }
  }
}

struct PageScaffold<Content: View>: View {
  let title: String
  var subtitle: String? = nil
  @ViewBuilder let content: () -> Content

  init(title: String, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.subtitle = subtitle
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 5) {
        Text(title)
          .font(.system(size: 26, weight: .bold, design: .rounded))
          .foregroundStyle(.primary)
        if let subtitle {
          Text(subtitle)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.primary.opacity(0.74))
        }
      }
      .padding(.horizontal, NodexTheme.pagePadding)
      .padding(.top, 34)
      .padding(.bottom, 16)

      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: NodexTheme.sectionSpacing) {
            content()
          }
          .padding(.horizontal, NodexTheme.pagePadding)
          .padding(.bottom, 32)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.pageScrollTo) { id in
          withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

extension View {
  /// 主窗口内容卡片：实色底 + 细边框，在内容区底色上有清晰对比，适配亮暗外观。
  func nodexCard(padding: CGFloat = 18) -> some View {
    self
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: NodexTheme.cardRadius, style: .continuous)
          .fill(NodexTheme.cardBackground)
      )
      .overlay(
        RoundedRectangle(cornerRadius: NodexTheme.cardRadius, style: .continuous)
          .strokeBorder(NodexTheme.cardBorder, lineWidth: 1)
      )
  }
}

struct NodexSectionTitle: View {
  let title: String
  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(.primary.opacity(0.82))
  }
}

struct NodexNotice: View {
  let symbol: String
  let text: String
  let tint: Color
  var onDismiss: (() -> Void)? = nil

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 9) {
      Image(systemName: symbol).foregroundStyle(tint).font(.system(size: 13, weight: .semibold))
      Text(text)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
      Spacer(minLength: 0)
      if let onDismiss {
        Button(action: onDismiss) {
          Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.primary.opacity(0.72))
            .frame(width: 22, height: 22).background(Color.primary.opacity(0.07), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("关闭提示")
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.30), lineWidth: 1))
  }
}
