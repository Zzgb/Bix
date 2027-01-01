import AppKit
import Combine
import Darwin
import SwiftUI
import UserNotifications

@main
enum NodexNativeMain {
  @MainActor static func main() {
    let application = NSApplication.shared
    let delegate = NativeAppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
  }
}

/// 纯 AppKit 应用入口：自己持有原生主窗口与 NSStatusItem，并向 SwiftUI 页面注入共享状态。
@MainActor
final class NativeAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  static weak var shared: NativeAppDelegate?

  private var mainWindow: NSWindow?
  private var statusBar: StatusBarController?
  private var foregroundObserver: NSObjectProtocol?
  private var dockPreferenceObserver: AnyCancellable?
  private var appliedDockPolicy: NSApplication.ActivationPolicy = .regular
  private let applicationIcon: NSImage? = {
    if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let image = NSImage(contentsOf: url) { return image }
    if let url = Bundle.main.url(forResource: "AppIcon-1024", withExtension: "png"), let image = NSImage(contentsOf: url) { return image }
    return nil
  }()

  func applicationDidFinishLaunching(_ notification: Notification) {
    Self.shared = self
    // 规则命中、操作结果等系统通知共用同一个中心：前台时也以横幅展示。
    UNUserNotificationCenter.current().delegate = self
    if let applicationIcon { NSApp.applicationIconImage = applicationIcon }
    // 应用内更新握手：更新助手经 open --env 注入随机 id，启动确认后回发，
    // 助手据此保留新版（此前宿主从未回发，应用内更新会误判回滚）。
    if let readyId = ProcessInfo.processInfo.environment["NODEX_UPDATE_READY"], !readyId.isEmpty {
      notify_post("io.github.zzgb.bix.ready.\(readyId)")
    }
    refreshLaunchServicesRegistration()
    buildMainMenu()
    NodexAppearance.apply(DisplayPreferences.shared.appearanceMode)
    CoreStore.shared.startPolling()
    UpdateChecker.shared.startAutoCheck()
    StatusBarController.shared.install(store: CoreStore.shared, preferences: DisplayPreferences.shared)
    statusBar = StatusBarController.shared
    dockPreferenceObserver = DisplayPreferences.shared.$hideDockIconWhenWindowHidden
      .sink { [weak self] _ in
        Task { @MainActor [weak self] in self?.syncDockVisibility() }
      }
    showMainWindow()
    Task { @MainActor in await CoreStore.shared.resumeAfterRelaunchIfNeeded() }
    let center = NotificationCenter.default
    center.addObserver(forName: NSApplication.didHideNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.syncMainWindowVisibility() }
    }
    center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.syncMainWindowVisibility() }
    }
    CoreStore.shared.trackForegroundApplication(NSWorkspace.shared.frontmostApplication)
    foregroundObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
      Task { @MainActor in _ = self; CoreStore.shared.trackForegroundApplication(app) }
    }
  }

  /// 只有主窗口真正可见（未隐藏、未最小化、未被完全遮挡）时才让轮询全速运行。
  private func syncMainWindowVisibility() {
    guard let window = mainWindow else {
      CoreStore.shared.setMainWindowVisible(false)
      syncDockVisibility()
      return
    }
    let visible = window.isVisible && !window.isMiniaturized && !NSApp.isHidden && window.occlusionState.contains(.visible)
    CoreStore.shared.setMainWindowVisible(visible)
    syncDockVisibility()
  }

  /// 主窗口关闭/隐藏时降级 accessory 隐藏 Dock 图标，重新显示时升级 regular。
  /// 反复替换 bundle 会让 LaunchServices 图标缓存失效（磁贴空白），
  /// 因此启动时先用 lsregister -f 刷新自身注册，策略切换本身在 macOS 27 上工作正常。
  private func syncDockVisibility() {
    let preference = DisplayPreferences.shared.hideDockIconWhenWindowHidden
    let minimized = mainWindow?.isMiniaturized == true
    let openAndVisible = mainWindow?.isVisible == true && !minimized && !NSApp.isHidden
    let shouldShowDock = !preference || openAndVisible || minimized
    applyDockVisibility(shouldShowDock)
  }

  private func applyDockVisibility(_ visible: Bool) {
    let target: NSApplication.ActivationPolicy = visible ? .regular : .accessory
    if visible, appliedDockPolicy != .regular { NSApp.activate(ignoringOtherApps: true) }
    guard appliedDockPolicy != target else { return }
    appliedDockPolicy = target
    if target == .regular, let applicationIcon { NSApp.applicationIconImage = applicationIcon }
    _ = NSApp.setActivationPolicy(target)
  }

  /// 刷新本 bundle 的 LaunchServices 注册，避免重装后 Dock 取到失效图标。
  private func refreshLaunchServicesRegistration() {
    let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    let bundlePath = Bundle.main.bundlePath
    guard FileManager.default.fileExists(atPath: lsregister) else { return }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: lsregister)
    task.arguments = ["-f", bundlePath]
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    try? task.run()
  }

  func windowDidChangeOcclusionState(_ notification: Notification) { syncMainWindowVisibility() }
  func windowDidMiniaturize(_ notification: Notification) { CoreStore.shared.setMainWindowVisible(false); syncDockVisibility() }
  func windowDidDeminiaturize(_ notification: Notification) { syncMainWindowVisibility() }
  func windowDidBecomeKey(_ notification: Notification) { syncMainWindowVisibility() }
  func windowWillClose(_ notification: Notification) {
    CoreStore.shared.setMainWindowVisible(false)
    // windowWillClose 时窗口 isVisible 仍为 true，延后到真正关闭后再判断是否隐藏 Dock。
    DispatchQueue.main.async { [weak self] in self?.syncDockVisibility() }
  }

  func showMainWindow() {
    if NSApp.isHidden { NSApp.unhide(nil) }
    if mainWindow == nil { mainWindow = makeMainWindow() }
    if let window = mainWindow {
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    }
    syncDockVisibility()
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.async { [weak self] in self?.syncMainWindowVisibility() }
  }

  private func makeMainWindow() -> NSWindow {
    let root = RootView()
      .environmentObject(CoreStore.shared)
      .environmentObject(DisplayPreferences.shared)
    let controller = NSHostingController(rootView: root)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    window.title = "Bix"
    window.delegate = self
    window.contentViewController = controller
    window.isReleasedWhenClosed = false
    window.minSize = NSSize(width: 920, height: 640)
    window.setFrameAutosaveName("NodexNativeMainWindow")
    // 隐藏标题栏区域：两列内容直接从窗口顶部铺满，系统红绿灯浮在左侧毛玻璃上方。
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    if #available(macOS 11.0, *) { window.titlebarSeparatorStyle = .none }
    window.isMovableByWindowBackground = true
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    if window.frame.width < 900 || window.frame.height < 620 {
      window.setFrame(NSRect(x: 0, y: 0, width: 1080, height: 740), display: false)
    }
    window.center()
    window.makeKeyAndOrderFront(nil)
    return window
  }

  /// 纯 AppKit 入口需要自己提供基础菜单，保证 Cmd+Q、复制、粘贴等标准快捷键可用。
  private func buildMainMenu() {
    let main = NSMenu()

    let appItem = NSMenuItem()
    let appMenu = NSMenu(title: "Bix")
    appMenu.addItem(withTitle: "关于 Bix", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
    settingsItem.target = self
    appMenu.addItem(settingsItem)
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "隐藏 Bix", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(withTitle: "退出 Bix", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    main.addItem(appItem)

    let editItem = NSMenuItem()
    let editMenu = NSMenu(title: "编辑")
    editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = editMenu
    main.addItem(editItem)

    let windowItem = NSMenuItem()
    let windowMenu = NSMenu(title: "窗口")
    windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowItem.submenu = windowMenu
    main.addItem(windowItem)

    NSApp.mainMenu = main
    NSApp.windowsMenu = windowMenu
  }

  /// macOS 标准 Cmd+, 快捷键：打开主窗口并切换到设置页。
  @objc private func openSettings() {
    NotificationCenter.default.post(name: .nodexOpenSettings, object: nil)
    showMainWindow()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { showMainWindow() }
    return true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    Task { @MainActor in
      let wasRunning = CoreStore.shared.isRunning
      do {
        try await NodexVPNController.shared.shutdown()
        CoreStore.shared.recordSessionStateForTermination(wasRunning)
        sender.reply(toApplicationShouldTerminate: true)
      } catch {
        CoreStore.shared.recordSessionStateForTermination(false)
        sender.reply(toApplicationShouldTerminate: false)
        NSAlert(error: error).runModal()
      }
    }
    return .terminateLater
  }
}

/// 菜单栏图标沿用仓库里的 NodexMenuBar 模板图片，自动适配亮暗菜单栏。
enum MenuBarIcon {
  static let image: NSImage = {
    if let named = NSImage(named: "nodex") {
      named.isTemplate = true
      named.size = NSSize(width: 18, height: 18)
      return named
    }
    let fallback = NSImage(systemSymbolName: "network", accessibilityDescription: "Bix") ?? NSImage(size: NSSize(width: 18, height: 18))
    fallback.isTemplate = true
    return fallback
  }()
}

extension NativeAppDelegate: UNUserNotificationCenterDelegate {
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    // 应用在前台时也显示右上角横幅；规则命中与操作结果使用同一路径。
    completionHandler([.banner, .list, .sound])
  }
}
