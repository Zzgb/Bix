import AppKit
import Combine
import SwiftUI

/// NSPopover 的宿主控制器：面板出现时让所属窗口成为键盘焦点窗口并激活应用。
/// 状态栏弹出的 NSPopover 默认不会自动成为 key window，导致 `.transient` 收不到外部点击与失焦事件。
@MainActor
private final class PopoverHostingController: NSHostingController<AnyView> {
  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeKeyAndOrderFront(view)
    NSApp.activate(ignoringOtherApps: true)
  }
}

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
  /// 菜单栏图标上的本地鼠标事件监听：用于在面板吞掉第二次点击之前识别双击。
  private var statusClickMonitor: Any?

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

    // 停止代理或出站模式为直连时，菜单栏图标置灰（只是变灰，仍可点击打开面板）。
    store.$snapshot
      .receive(on: DispatchQueue.main)
      .sink { [weak self] snapshot in self?.updateStatusIcon(snapshot: snapshot) }
      .store(in: &cancellables)
    // 外观设置变化时同步面板色调（NSPopover 自带窗口不会总是继承 NSApp.appearance）。
    preferences.$appearanceMode
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.syncPopoverAppearance() }
      .store(in: &cancellables)

    // 失去焦点时收起面板：transient 只处理本应用内的点击外部，这里补上应用失活、弹窗窗口失焦与其他应用被激活三种情况。
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(applicationDidResignActive(_:)), name: NSApplication.didResignActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(windowDidResignKey(_:)), name: NSWindow.didResignKeyNotification, object: nil)
    center.addObserver(self, selector: #selector(applicationDidHide(_:)), name: NSApplication.didHideNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(otherApplicationDidActivate(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)

    // 第一次点击会立即弹出 NSPopover；第二次点击落在图标上时，transient 面板会先把它当成“点击外部”关闭，
    // 按钮的 mouseUp 动作收不到 clickCount == 2。这里在事件分发前监听图标的鼠标按下：
    // 左键双击始终直接打开主窗口；按左右键各自的设置，绑定为「显示主窗口」的一侧在按下时直接打开（不依赖面板是否已打开）。
    statusClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
      guard let self, let button = self.statusItem?.button, event.window === button.window else { return event }
      let leftOpensMain = (self.preferences?.menuBarLeftClickAction ?? DisplayPreferences.menuBarClickMenu) == DisplayPreferences.menuBarClickWindow
      let rightOpensMain = (self.preferences?.menuBarRightClickAction ?? DisplayPreferences.menuBarClickWindow) == DisplayPreferences.menuBarClickWindow
      switch event.type {
      case .leftMouseDown:
        if event.clickCount >= 2 || leftOpensMain {
          self.closePopover()
          NativeAppDelegate.shared?.showMainWindow()
          return nil
        }
      case .rightMouseDown:
        if rightOpensMain {
          self.closePopover()
          NativeAppDelegate.shared?.showMainWindow()
          return nil
        }
      default:
        break
      }
      return event
    }

    let root = MenuPanelView(layout: layout, closePopover: { [weak self] in self?.closePopover() })
      .environmentObject(store)
      .environmentObject(preferences)
    let controller = PopoverHostingController(rootView: AnyView(root))
    if #available(macOS 13.0, *) { controller.sizingOptions = [.preferredContentSize] }
    hosting = controller
    popover.contentViewController = controller
    popover.contentSize = NSSize(width: MenuPanelLayout.mainWidth, height: layout.mainHeight)
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
    // 面板高度跟随主菜单真实内容高度（上限 maxPanelHeight，可自适应变矮）；三级侧栏与主菜单同高，打开时只横向加宽。
    layout.$mainHeight
      .combineLatest(layout.$nodePanelOpen)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] height, sideOpen in
        guard let self else { return }
        let main = min(max(height.rounded(), 120), MenuPanelLayout.maxPanelHeight)
        let next = NSSize(width: sideOpen ? MenuPanelLayout.mainWidth + 1 + MenuPanelLayout.cascadeWidth : MenuPanelLayout.mainWidth,
                          height: main)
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

  /// 按连接状态刷新菜单栏图标外观：未运行或直连模式置灰。
  private func updateStatusIcon(snapshot: NativeCoreSnapshot?) {
    guard let button = statusItem?.button else { return }
    let dimmed = snapshot?.state != "running" || snapshot?.mode == "direct"
    if button.appearsDisabled != dimmed { button.appearsDisabled = dimmed }
    button.setAccessibilityValue(dimmed ? (snapshot?.state == "running" ? "直连模式" : "已停止") : "代理运行中")
  }

  @objc private func applicationDidResignActive(_ notification: Notification) {
    closePopover()
  }

  @objc private func applicationDidHide(_ notification: Notification) {
    closePopover()
  }

  /// 面板所在窗口不再是键盘焦点窗口（点到别的窗口/桌面等）时收起。
  @objc private func windowDidResignKey(_ notification: Notification) {
    guard popover.isShown, let window = notification.object as? NSWindow,
          let panelWindow = hosting?.view.window, window === panelWindow else { return }
    closePopover()
  }

  /// 其他应用被激活（⌘Tab、点击 Dock/其他窗口、Spotlight 等）时收起；即使当前应用本来就没有成为前台也生效。
  @objc private func otherApplicationDidActivate(_ notification: Notification) {
    guard popover.isShown else { return }
    if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
       app.bundleIdentifier == Bundle.main.bundleIdentifier { return }
    closePopover()
  }

  @objc private func togglePopover(_ sender: Any?) {
    let event = NSApp.currentEvent
    // 左键双击始终直接打开主窗口（正常情况下第二次按下已在本地监听里被拦截，这里兜底）。
    if let event, event.type == .leftMouseUp, event.clickCount >= 2 {
      closePopover()
      NativeAppDelegate.shared?.showMainWindow()
      return
    }
    // 按左右键各自的设置决定这一次点击是开关菜单还是打开主窗口：默认左键菜单、右键主窗口。
    let leftOpensMain = (preferences?.menuBarLeftClickAction ?? DisplayPreferences.menuBarClickMenu) == DisplayPreferences.menuBarClickWindow
    let rightOpensMain = (preferences?.menuBarRightClickAction ?? DisplayPreferences.menuBarClickWindow) == DisplayPreferences.menuBarClickWindow
    let isRightClick = event?.type == .rightMouseUp
    let opensMain = isRightClick ? rightOpensMain : leftOpensMain
    if opensMain {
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
    syncPopoverAppearance()
    // 面板弹出前先捕获真实前台应用，供菜单「添加规则…」使用。
    store?.captureFrontmostForQuickAdd()
    store?.setMenuPanelOpen(true)
    store?.refreshNow()
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    syncPopoverAppearance()
    // 与 viewDidAppear 中的处理一致：弹出即激活应用并把面板设为 key window，之后点击其他应用/桌面由 .transient 原生收起。
    NSApp.activate(ignoringOtherApps: true)
    if let window = hosting?.view.window { window.makeKey() }
  }

  /// 把外观设置应用到状态栏按钮与面板窗口：跟随系统时清空覆盖，浅色/深色时强制对应外观。
  private func syncPopoverAppearance() {
    statusItem?.button?.appearance = NodexAppearance.nsAppearance(for: DisplayPreferences.shared.appearanceMode)
    hosting?.view.window?.appearance = NodexAppearance.nsAppearance(for: DisplayPreferences.shared.appearanceMode)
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
