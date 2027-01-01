import AppKit
import Combine
import SwiftUI

/// 使用 AppKit 的 NSStatusItem + NSPopover 承载自绘 SwiftUI 面板。
/// 不再依赖 SwiftUI MenuBarExtra 的菜单重建：面板打开期间数据每秒更新也只刷新文本，
/// 不会重建菜单、闪烁或丢失点击。
@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
  static let shared = StatusBarController()

  private var statusItem: NSStatusItem?
  private let popover = NSPopover()
  private var hosting: NSHostingController<AnyView>?
  private var store: CoreStore?
  private var preferences: DisplayPreferences?
  private let layout = MenuPanelLayout()
  private var cancellables = Set<AnyCancellable>()

  private override init() { super.init() }

  func install(store: CoreStore, preferences: DisplayPreferences) {
    guard statusItem == nil else { return }
    self.store = store
    self.preferences = preferences
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = item.button {
      button.image = MenuBarIcon.image
      button.imagePosition = .imageOnly
      button.target = self
      button.action = #selector(togglePopover(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.setAccessibilityLabel("Bix")
    }
    statusItem = item

    let root = MenuPanelView(layout: layout, closePopover: { [weak self] in self?.closePopover() })
      .environmentObject(store)
      .environmentObject(preferences)
    let controller = NSHostingController(rootView: AnyView(root))
    if #available(macOS 13.0, *) { controller.sizingOptions = [.preferredContentSize] }
    hosting = controller
    popover.contentViewController = controller
    popover.contentSize = NSSize(width: 360, height: layout.mainHeight)
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
    // 菜单面板高度由主菜单实际内容决定；「节点选择」打开侧栏时只横向加宽，不整页替换主菜单。
    layout.$mainHeight
      .combineLatest(layout.$nodePanelOpen, layout.$cascadeHeight)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] height, sideOpen, cascadeHeight in
        guard let self else { return }
        let main = min(max(height.rounded(), 120), 780)
        let cascade = min(max(cascadeHeight.rounded(), 220), 620)
        let next = NSSize(width: sideOpen ? 1013 : 360, height: sideOpen ? max(main, cascade) : main)
        if abs(self.popover.contentSize.width - next.width) > 0.5 || abs(self.popover.contentSize.height - next.height) > 0.5 {
          self.popover.contentSize = next
        }
      }
      .store(in: &cancellables)
    #if DEBUG
    // 仅本地调试预览：NODEX_NATIVE_PREVIEW_POPOVER=1 时自动展开面板，方便截图核对。
    if ProcessInfo.processInfo.environment["NODEX_NATIVE_PREVIEW_POPOVER"] == "1" {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.showPopover() }
    }
    #endif
  }

  @objc private func togglePopover(_ sender: Any?) {
    // 双击状态栏图标：直接打开主窗口（先收起面板）。
    if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount >= 2 {
      closePopover()
      NativeAppDelegate.shared?.showMainWindow()
      return
    }
    if popover.isShown {
      closePopover()
    } else {
      showPopover()
    }
  }

  private func showPopover() {
    guard let button = statusItem?.button else { return }
    // 面板弹出前先捕获真实前台应用，供菜单「添加规则…」使用。
    store?.captureFrontmostForQuickAdd()
    store?.setMenuPanelOpen(true)
    store?.refreshNow()
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
  }

  func closePopover() {
    store?.setMenuPanelOpen(false)
    if popover.isShown { popover.performClose(nil) }
  }

  func popoverDidClose(_ notification: Notification) {
    store?.setMenuPanelOpen(false)
    // 关闭面板后收起节点三级侧栏，下次打开回到主菜单。
    layout.closeNodePanel()
  }
}
