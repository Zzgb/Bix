import AppKit
import Combine
import Foundation

/// 菜单面板里每一项信息的独立显示开关，保存在本应用的 UserDefaults 中。
/// 默认全部显示；用户可在主窗口「设置」里逐项关闭。
@MainActor
final class DisplayPreferences: ObservableObject {
  static let shared = DisplayPreferences()

  private static let prefix = "nodex.native.menu."

  private let defaults = UserDefaults.standard

  /// 外观模式：system / light / dark。修改后立即应用到整个原生应用。
  @Published var appearanceMode: String { didSet { save("appearanceMode", appearanceMode); NodexAppearance.apply(appearanceMode) } }

  /// 主窗口关闭或 App 隐藏时隐藏 Dock 图标，只保留菜单栏图标；默认开启。
  @Published var hideDockIconWhenWindowHidden: Bool { didSet { save("hideDockIconWhenWindowHidden", hideDockIconWhenWindowHidden) } }

  /// 菜单栏图标左右键行为分别独立设置：默认左键显示菜单、右键显示主窗口；每一项都可单独改为显示菜单或显示主窗口。
  static let menuBarClickMenu = "menu"
  static let menuBarClickWindow = "window"
  @Published var menuBarLeftClickAction: String { didSet { save("menuBarLeftClickAction", menuBarLeftClickAction) } }
  @Published var menuBarRightClickAction: String { didSet { save("menuBarRightClickAction", menuBarRightClickAction) } }

  /// 上传与下载速率共用一个开关。
  @Published var showRates: Bool { didSet { save("showRates", showRates) } }
  @Published var showTodayTraffic: Bool { didSet { save("showTodayTraffic", showTodayTraffic) } }
  @Published var showSubscriptionUsage: Bool { didSet { save("showSubscriptionUsage", showSubscriptionUsage) } }
  @Published var showPolicyGroup: Bool { didSet { save("showPolicyGroup", showPolicyGroup) } }
  /// 菜单栏活跃连接的显示方式：off（关闭）/ count（活跃连接数）/ list（活跃连接列表）。
  @Published var menuConnectionsMode: String { didSet { save("menuConnectionsMode", menuConnectionsMode) } }
  /// 活跃连接列表显示条数：1 / 3 / 5。
  @Published var menuConnectionsCount: Int { didSet { save("menuConnectionsCount", menuConnectionsCount) } }
  @Published var showLocalPorts: Bool { didSet { save("showLocalPorts", showLocalPorts) } }
  @Published var showMemoryRuntime: Bool { didSet { save("showMemoryRuntime", showMemoryRuntime) } }
  @Published var showQuickSwitches: Bool { didSet { save("showQuickSwitches", showQuickSwitches) } }
  @Published var showSystemProxySwitch: Bool { didSet { save("showSystemProxySwitch", showSystemProxySwitch) } }
  @Published var showTunSwitch: Bool { didSet { save("showTunSwitch", showTunSwitch) } }
  @Published var showStartupSwitch: Bool { didSet { save("showStartupSwitch", showStartupSwitch) } }
  @Published var showTerminalCommand: Bool { didSet { save("showTerminalCommand", showTerminalCommand) } }
  @Published var showQuickAddRule: Bool { didSet { save("showQuickAddRule", showQuickAddRule) } }

  private init() {
    let savedAppearance = defaults.string(forKey: Self.prefix + "appearanceMode") ?? "system"
    appearanceMode = ["system", "light", "dark"].contains(savedAppearance) ? savedAppearance : "system"
    hideDockIconWhenWindowHidden = Self.load(defaults, "hideDockIconWhenWindowHidden")
    let savedLeftClick = defaults.string(forKey: Self.prefix + "menuBarLeftClickAction") ?? Self.menuBarClickMenu
    menuBarLeftClickAction = [Self.menuBarClickMenu, Self.menuBarClickWindow].contains(savedLeftClick) ? savedLeftClick : Self.menuBarClickMenu
    let savedRightClick = defaults.string(forKey: Self.prefix + "menuBarRightClickAction") ?? Self.menuBarClickWindow
    menuBarRightClickAction = [Self.menuBarClickMenu, Self.menuBarClickWindow].contains(savedRightClick) ? savedRightClick : Self.menuBarClickWindow
    showRates = Self.load(defaults, "showRates")
    showTodayTraffic = Self.load(defaults, "showTodayTraffic")
    showSubscriptionUsage = Self.load(defaults, "showSubscriptionUsage")
    showPolicyGroup = Self.load(defaults, "showPolicyGroup")
    if let savedMode = defaults.string(forKey: Self.prefix + "menuConnectionsMode"), ["off", "count", "list"].contains(savedMode) {
      menuConnectionsMode = savedMode
    } else {
      // 旧版本只有「活跃连接数」开关，按它迁移。
      menuConnectionsMode = Self.load(defaults, "showActiveConnections") ? "count" : "off"
    }
    let savedCount = defaults.integer(forKey: Self.prefix + "menuConnectionsCount")
    menuConnectionsCount = [1, 3, 5].contains(savedCount) ? savedCount : 3
    showLocalPorts = Self.load(defaults, "showLocalPorts")
    showMemoryRuntime = Self.load(defaults, "showMemoryRuntime")
    showQuickSwitches = Self.load(defaults, "showQuickSwitches")
    showSystemProxySwitch = Self.load(defaults, "showSystemProxySwitch")
    showTunSwitch = Self.load(defaults, "showTunSwitch")
    showStartupSwitch = Self.load(defaults, "showStartupSwitch")
    showTerminalCommand = Self.load(defaults, "showTerminalCommand")
    showQuickAddRule = Self.load(defaults, "showQuickAddRule")
    // 清理旧版本遗留的独立开关，避免设置页再出现已移除的功能。
    defaults.removeObject(forKey: Self.prefix + "showUploadRate")
    defaults.removeObject(forKey: Self.prefix + "showDownloadRate")
    defaults.removeObject(forKey: Self.prefix + "showLanSwitch")
  }

  private static func load(_ defaults: UserDefaults, _ name: String) -> Bool {
    guard defaults.object(forKey: prefix + name) != nil else { return true }
    return defaults.bool(forKey: prefix + name)
  }

  private func save(_ name: String, _ value: Bool) {
    defaults.set(value, forKey: Self.prefix + name)
  }

  private func save(_ name: String, _ value: String) {
    defaults.set(value, forKey: Self.prefix + name)
  }

  private func save(_ name: String, _ value: Int) {
    defaults.set(value, forKey: Self.prefix + name)
  }

  /// 概览胶囊里至少有一行会显示时才渲染；活跃连接只有「活跃连接数」模式进概览胶囊（列表模式是独立胶囊），
  /// 与 MenuPanelView.overviewCapsule 内部的行条件逐项对应，避免出现空胶囊。
  var hasAnyOverview: Bool {
    showRates || showTodayTraffic || showSubscriptionUsage || showPolicyGroup
      || menuConnectionsMode == "count" || showLocalPorts || showMemoryRuntime
  }
}
