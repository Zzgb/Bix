import AppKit
import Combine
import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
  case menuBar
  case general
  case notifications
  case about

  var id: String { rawValue }

  var title: String {
    switch self {
    case .menuBar: return "菜单栏"
    case .general: return "通用"
    case .notifications: return "通知"
    case .about: return "关于"
    }
  }

  var symbol: String {
    switch self {
    case .menuBar: return "menubar.rectangle"
    case .general: return "gearshape.fill"
    case .notifications: return "bell.fill"
    case .about: return "info.circle.fill"
    }
  }
}

@MainActor
private final class SettingsViewModel: ObservableObject {
  @Published var section: SettingsSection = .menuBar
  @Published var browserBundle = "com.apple.safari"
  @Published var showClearLogsConfirm = false
  @Published var showClearStatsConfirm = false
  @Published var noticeCategory: NoticeCategory = .subscription

  var installedBrowsers: [BrowserAutomationTarget] {
    BrowserAutomationTarget.supported.filter { target in
      target.bundleId == "com.apple.safari" || NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleId) != nil
    }
  }
}

/// 设置页：二级菜单（左列分类、右列对应设置项），便于后续继续容纳原版更多设置分类。
struct SettingsView: View {
  @EnvironmentObject private var store: CoreStore
  @EnvironmentObject private var prefs: DisplayPreferences
  @StateObject private var model = SettingsViewModel()
  @StateObject private var updateChecker = UpdateChecker.shared

  var body: some View {
    HStack(spacing: 0) {
      secondaryMenu
      Rectangle().fill(NodexTheme.sidebarDivider).frame(width: 1)
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          detailHeader
          detailContent
            .id(model.section)
            .task(id: model.section) {
              switch model.section {
              case .general: await store.refreshTrafficRetention()
              case .notifications: await store.refreshNotificationPermissionStatus()
              default: break
              }
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 36)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var secondaryMenu: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("设置")
        .font(.system(size: 24, weight: .bold, design: .rounded))
        .foregroundStyle(.primary)
        .padding(.horizontal, 12)
        .padding(.top, 36)
        .padding(.bottom, 14)
      ForEach(SettingsSection.allCases) { section in
        Button(action: { model.section = section }) {
          HStack(spacing: 9) {
            Image(systemName: section.symbol)
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(model.section == section ? Color.accentColor : Color.primary.opacity(0.78))
              .frame(width: 18)
            Text(section.title)
              .font(.system(size: 13, weight: model.section == section ? .semibold : .medium))
              .foregroundStyle(.primary)
            Spacer()
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .fill(model.section == section ? Color.accentColor.opacity(0.15) : Color.clear)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.section == section ? .isSelected : [])
      }
      Spacer()
    }
    .frame(width: 186)
    .padding(.horizontal, 10)
  }

  private var detailHeader: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(model.section.title)
        .font(.system(size: 22, weight: .bold, design: .rounded))
        .foregroundStyle(.primary)
    }
    .padding(.bottom, 2)
  }

  @ViewBuilder private var detailContent: some View {
    switch model.section {
    case .menuBar: menuSection
    case .general: generalSection
    case .notifications: notificationsSection
    case .about: aboutSection
    }
  }

  /// 菜单栏：点击行为 + 信息显示 + 快捷入口。
  private var menuSection: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 12) {
        Text("点击行为").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
        VStack(alignment: .leading, spacing: 14) {
          SettingsRow(title: "左键点击") {
            Picker("左键点击", selection: $prefs.menuBarLeftClickAction) {
              Text("显示菜单").tag(DisplayPreferences.menuBarClickMenu)
              Text("显示主窗口").tag(DisplayPreferences.menuBarClickWindow)
            }
            .labelsHidden().pickerStyle(.menu).controlSize(.small)
          }
          SettingsRow(title: "右键点击") {
            Picker("右键点击", selection: $prefs.menuBarRightClickAction) {
              Text("显示菜单").tag(DisplayPreferences.menuBarClickMenu)
              Text("显示主窗口").tag(DisplayPreferences.menuBarClickWindow)
            }
            .labelsHidden().pickerStyle(.menu).controlSize(.small)
          }
        }
        .nodexCard()
      }
      VStack(alignment: .leading, spacing: 12) {
        Text("显示信息").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
        VStack(alignment: .leading, spacing: 14) {
          SettingsToggleRow(title: "实时速率", isOn: $prefs.showRates)
          SettingsToggleRow(title: "今日流量", isOn: $prefs.showTodayTraffic)
          SettingsToggleRow(title: "订阅流量与到期", isOn: $prefs.showSubscriptionUsage)
          SettingsToggleRow(title: "当前策略", isOn: $prefs.showPolicyGroup)
          SettingsRow(title: "活跃连接") {
            Picker("活跃连接", selection: $prefs.menuConnectionsMode) {
              Text("关闭").tag("off")
              Text("活跃连接数").tag("count")
              Text("活跃连接列表").tag("list")
            }
            .labelsHidden().pickerStyle(.menu).controlSize(.small)
          }
          if prefs.menuConnectionsMode == "list" {
            SettingsRow(title: "列表条数") {
              Picker("列表条数", selection: $prefs.menuConnectionsCount) {
                Text("1 条").tag(1)
                Text("3 条").tag(3)
                Text("5 条").tag(5)
              }
              .labelsHidden().pickerStyle(.segmented).controlSize(.small)
            }
          }
          SettingsToggleRow(title: "本地端口", isOn: $prefs.showLocalPorts)
          SettingsToggleRow(title: "内存与运行时间", isOn: $prefs.showMemoryRuntime)
        }
        .nodexCard()
      }
      VStack(alignment: .leading, spacing: 12) {
        Text("快捷入口").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
        VStack(alignment: .leading, spacing: 14) {
          SettingsToggleRow(title: "显示快捷开关区域", isOn: $prefs.showQuickSwitches)
          SettingsToggleRow(title: "系统代理开关", isOn: $prefs.showSystemProxySwitch)
          SettingsToggleRow(title: "TUN 模式开关", isOn: $prefs.showTunSwitch)
          SettingsToggleRow(title: "自启动开关", isOn: $prefs.showStartupSwitch)
          SettingsToggleRow(title: "复制终端代理命令", isOn: $prefs.showTerminalCommand)
          SettingsToggleRow(title: "为当前 App 或 URL 添加规则", isOn: $prefs.showQuickAddRule)
        }
        .nodexCard()
      }
    }
  }

  /// 浏览器自动化权限：只用于「为当前 App 或 URL 添加规则」读取当前标签页域名；拒绝后不再自动请求。
  private var browserAutomationCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text("浏览器访问权限").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Text(store.browserAutomationStatusText(for: model.browserBundle))
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(statusColor(store.browserAutomationStates[model.browserBundle]))
          .padding(.horizontal, 7).padding(.vertical, 2)
          .background(statusColor(store.browserAutomationStates[model.browserBundle]).opacity(0.12), in: Capsule())
        Spacer()
      }
      Text("读取浏览器当前标签页域名需要 macOS 自动化授权")
        .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 10) {
        Spacer(minLength: 12)
        Picker("浏览器", selection: $model.browserBundle) {
          ForEach(model.installedBrowsers) { browser in Text(browser.name).tag(browser.bundleId) }
        }
        .labelsHidden().pickerStyle(.menu)
        Button("请求授权 / 重新授权") { store.requestBrowserAutomation(bundleId: model.browserBundle) }.buttonStyle(.bordered)
        Button("打开系统设置") {
          if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
          }
        }.buttonStyle(.bordered)
      }
      if let notice = store.browserPermissionNotice {
        NodexNotice(symbol: "hand.raised.fill", text: notice, tint: .accentColor)
      }
    }
    .nodexCard()
  }

  private func statusColor(_ status: String?) -> Color {
    switch status {
    case "allowed": return .green
    case "denied": return .orange
    default: return .secondary
    }
  }

  private var updatesSection: some View {
    VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 16) {
        SettingsToggleRow(
          title: "定时自动更新订阅",
          isOn: Binding(get: { store.autoUpdateEnabled }, set: { store.setAutoUpdateEnabled($0) }),
          disabled: store.autoUpdateRunning
        )
        Divider().opacity(0.4)
        SettingsRow(title: "更新间隔") {
          Picker("更新间隔", selection: Binding(get: { store.autoUpdateIntervalHours }, set: { store.setAutoUpdateIntervalHours($0) })) {
            Text("每 1 小时").tag(1)
            Text("每 3 小时").tag(3)
            Text("每 6 小时").tag(6)
            Text("每 12 小时").tag(12)
            Text("每 24 小时").tag(24)
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .disabled(store.autoUpdateRunning || !store.autoUpdateEnabled)
        }
        Divider().opacity(0.4)
        SettingsRow(title: "节点自动测速间隔", subtitle: "自动检测当前所选节点的延迟与连通性，结果显示在节点页与三级菜单；最低 1 分钟") {
          Picker("节点自动测速间隔", selection: Binding(get: { store.autoNodeProbeIntervalMinutes }, set: { store.setAutoNodeProbeIntervalMinutes($0) })) {
            ForEach(CoreStore.autoNodeProbeIntervalOptions, id: \.self) { minutes in
              Text("每 \(minutes) 分钟").tag(minutes)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
        }
        Divider().opacity(0.4)
        SettingsRow(title: "立即更新全部订阅") {
          HStack(spacing: 8) {
            if store.autoUpdateRunning { ProgressView().controlSize(.small) }
            Button(store.autoUpdateRunning ? "正在更新…" : "立即检查更新") { store.checkSubscriptionsNow() }
              .buttonStyle(.borderedProminent)
              .disabled(store.autoUpdateRunning || store.busy || store.refreshingProfileId != nil)
          }
        }
        if let last = store.autoUpdateLastRun {
          HStack(spacing: 8) {
            Image(systemName: "clock").font(.system(size: 11.5)).foregroundStyle(Color.accentColor)
            Text("上次执行：\(Self.dateFormatter.string(from: last))").font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.8)).monospacedDigit()
          }
        }
        if let summary = store.autoUpdateSummary, !summary.isEmpty {
          NodexNotice(symbol: summary.contains("失败") ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", text: summary, tint: summary.contains("失败") ? .orange : .green)
        }
      }
      .nodexCard(padding: 18)
    }
  }

  private var generalSection: some View {
    VStack(alignment: .leading, spacing: 18) {
      // 1. 内存保护（低占用第一优先级）
      VStack(alignment: .leading, spacing: 14) {
        SettingsRow(title: "客户端 + 内核内存") {
          Text(store.nativeFootprintBytes.map { nodexBytes(Int64($0)) } ?? "—")
            .font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(.primary).monospacedDigit()
        }
        Divider().opacity(0.4)
        SettingsToggleRow(
          title: "自动内存保护",
          isOn: Binding(get: { store.memoryGuardEnabled }, set: { store.setMemoryGuardEnabled($0) })
        )
        if let action = store.memoryGuardLastAction {
          NodexNotice(symbol: "memorychip.fill", text: action, tint: .orange)
        }
      }
      .nodexCard()

      // 2. 订阅更新
      updatesSection

      // 3. 节点测速设置
      NodeTestSettingsCard()

      // 4. 登录启动
      SettingsToggleRow(
        title: "登录后自动运行 Bix",
        subtitle: store.startupRequiresApproval ? "需要在系统设置 → 通用 → 登录项中批准" : "随 macOS 登录自动启动原生客户端",
        isOn: Binding(get: { store.startupEnabled }, set: { store.setStartup($0) }),
        disabled: store.busy
      )
      .nodexCard()

      // 5. 连接分页、统计保存时长与数据清理
      VStack(alignment: .leading, spacing: 14) {
        SettingsRow(title: "活跃连接每页条数") {
          Picker("活跃连接每页条数", selection: Binding(get: { store.connectionsPageSize }, set: { store.setConnectionsPageSize($0) })) {
            Text("5 条").tag(5)
            Text("10 条").tag(10)
          }
          .pickerStyle(.segmented).labelsHidden()
        }
        Divider().opacity(0.4)
        SettingsRow(title: "统计记录保存时长") {
          Picker("统计记录保存时长", selection: Binding(get: { store.trafficRetentionDays }, set: { store.setTrafficRetentionDays($0) })) {
            ForEach([7, 30, 90, 180], id: \.self) { days in Text("\(days) 天").tag(days) }
            if !([7, 30, 90, 180].contains(store.trafficRetentionDays)) {
              Text("\(store.trafficRetentionDays) 天").tag(store.trafficRetentionDays)
            }
          }
          .labelsHidden().pickerStyle(.menu).disabled(store.busy)
        }
        Divider().opacity(0.4)
        SettingsRow(title: "数据清理") {
          HStack(spacing: 8) {
            Button("清空运行日志") { model.showClearLogsConfirm = true }
              .buttonStyle(.bordered).controlSize(.small).disabled(store.busy)
              .alert("确认清空运行日志？", isPresented: $model.showClearLogsConfirm) {
                Button("取消", role: .cancel) {}
                Button("清空日志", role: .destructive) { store.clearLogs() }
              } message: { Text("将删除全部运行日志且无法恢复。") }
            Button("清空统计记录") { model.showClearStatsConfirm = true }
              .buttonStyle(.bordered).controlSize(.small).disabled(store.busy)
              .alert("确认清空全部统计记录？", isPresented: $model.showClearStatsConfirm) {
                Button("取消", role: .cancel) {}
                Button("清空统计", role: .destructive) { store.clearAllStatistics() }
              } message: { Text("将删除所有订阅的本地流量统计历史且无法恢复。") }
          }
        }
      }
      .nodexCard()

      // 6. 日志写入设置
      LogWriteSettingsCard()

      // 7. 外观与窗口
      VStack(alignment: .leading, spacing: 14) {
        SettingsRow(title: "外观模式") {
          Picker("外观模式", selection: $prefs.appearanceMode) {
            Text("跟随系统").tag("system")
            Text("浅色").tag("light")
            Text("深色").tag("dark")
          }
          .pickerStyle(.segmented).labelsHidden()
        }
        Divider().opacity(0.4)
        SettingsToggleRow(title: "主窗口隐藏时隐藏 Dock 图标", isOn: $prefs.hideDockIconWhenWindowHidden)
      }
      .nodexCard()

      // 8. 浏览器自动化权限（高级权限项放最后）
      browserAutomationCard
    }
  }

  /// 通知分页：系统通知权限与各项通知开关放在一起，权限是开关生效的前提。
  private var notificationsSection: some View {
    VStack(alignment: .leading, spacing: 18) {
      notificationPermissionCard
      if noticePermissionGranted { noticeSettingsCard }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await store.refreshNotificationPermissionStatus() }
    }
  }

  /// 系统通知权限：操作结果与规则命中共用；被拒绝时可在系统通知设置中重新开启，应用内右上角提示继续兜底。
  private var notificationPermissionCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text("系统通知").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Text(notificationPermissionText)
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(notificationPermissionColor)
          .padding(.horizontal, 7).padding(.vertical, 2)
          .background(notificationPermissionColor.opacity(0.12), in: Capsule())
        Spacer()
      }
      Text("操作结果与规则命中通过 macOS 通知中心显示（应用在前台也显示右上角横幅）。拒绝或关闭通知后，操作结果会自动退回应用内右上角的兜底提示，不会没有任何反馈。")
        .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 10) {
        Spacer(minLength: 12)
        Button("请求授权 / 重新授权") { store.requestNotificationPermission() }.buttonStyle(.bordered)
        Button("打开系统通知设置") { store.openSystemNotificationSettings() }.buttonStyle(.bordered)
      }
    }
    .nodexCard()
  }

  private var notificationPermissionText: String {
    switch store.notificationPermissionStatus {
    case "authorized": return "已授权"
    case "provisional": return "已授权（临时）"
    case "denied": return "已拒绝"
    case "notDetermined": return "未请求"
    default: return "检测中"
    }
  }

  private var noticePermissionGranted: Bool {
    store.notificationPermissionStatus == "authorized" || store.notificationPermissionStatus == "provisional"
  }

  /// 通知项开关：仅在系统通知已授权时展示；分类分段切换，避免 30 项平铺一屏。
  private var noticeSettingsCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("通知项").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
      Text("关闭某一项后不再发送对应的系统通知，事件仍会写入运行日志。")
        .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
      // 设置右栏在最小窗口下约 440pt，八个分类单行分段会截断，拆成两行。
      VStack(spacing: 6) {
        noticeCategoryPicker(Array(NoticeCategory.allCases.prefix(4)))
        noticeCategoryPicker(Array(NoticeCategory.allCases.suffix(4)))
      }
      VStack(alignment: .leading, spacing: 14) {
        ForEach(NoticeItem.items(in: model.noticeCategory)) { item in
          SettingsToggleRow(
            title: item.title,
            isOn: Binding(
              get: { store.noticeEnabled(item.id) },
              set: { store.setNoticeEnabled(item.id, $0) }
            )
          )
        }
      }
    }
    .nodexCard()
  }

  private func noticeCategoryPicker(_ categories: [NoticeCategory]) -> some View {
    Picker("通知分类", selection: $model.noticeCategory) {
      ForEach(categories) { category in
        Text(category.title).tag(category)
      }
    }
    .labelsHidden().pickerStyle(.segmented).controlSize(.small)
  }

  private var notificationPermissionColor: Color {
    switch store.notificationPermissionStatus {
    case "authorized", "provisional": return .green
    case "denied": return .orange
    default: return .secondary
    }
  }

  private var aboutSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      AboutRow(title: "客户端", value: "Bix · 越过边界，隐去来路")
      AboutRow(title: "版本", value: versionText, badge: updateChecker.updateAvailable ? "NEW" : nil)
      AboutRow(title: "内核", value: store.snapshot?.coreVersion ?? "未获取")
      Divider().opacity(0.4).padding(.vertical, 4)
      SettingsRow(title: "检查更新") {
        HStack(spacing: 8) {
          if updateChecker.updateAvailable, updateChecker.installMethod == .homebrew {
            Button(updateChecker.copiedBrewCommand ? "已复制" : "复制更新命令") { updateChecker.copyBrewUpdateCommand() }
              .buttonStyle(.bordered).controlSize(.small)
              .help(UpdateChecker.brewUpdateCommand)
          }
          if let url = updateChecker.releaseURL {
            Button("打开 GitHub 发布页") { NSWorkspace.shared.open(url) }.buttonStyle(.bordered).controlSize(.small)
          }
          Button(updateChecker.checking ? "检查中…" : "检查更新") { updateChecker.check() }
            .buttonStyle(.borderedProminent).controlSize(.small).disabled(updateChecker.checking)
        }
      }
      SettingsRow(title: "自动检测更新") {
        Toggle("", isOn: Binding(get: { updateChecker.autoCheckEnabled }, set: { updateChecker.autoCheckEnabled = $0 }))
          .labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityLabel("自动检测更新")
      }
      if updateChecker.autoCheckEnabled {
        SettingsRow(title: "检测间隔") {
          Picker("检测间隔", selection: Binding(get: { updateChecker.intervalHours }, set: { updateChecker.intervalHours = $0 })) {
            ForEach(UpdateChecker.intervalOptions, id: \.self) { hours in
              Text(hours == 24 ? "每 24 小时（默认）" : "每 \(hours) 小时").tag(hours)
            }
          }
          .labelsHidden().pickerStyle(.menu)
        }
      }
      if let status = updateChecker.status {
        NodexNotice(symbol: status.contains("失败") ? "exclamationmark.triangle.fill" : (status.contains("发现新版本") ? "arrow.up.circle.fill" : "checkmark.circle.fill"), text: status, tint: status.contains("失败") ? .orange : (status.contains("发现新版本") ? .green : .accentColor))
      }
    }
    .nodexCard()
  }

  private var versionText: String {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    let build = info?["CFBundleVersion"] as? String ?? "1"
    return "\(short) (\(build))"
  }

  private static let dateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm:ss"
    return formatter
  }()
}

/// 设置行：左侧标题（可带副标题），右侧控件一律贴右对齐。
private struct SettingsRow<Trailing: View>: View {
  let title: String
  var subtitle: String? = nil
  @ViewBuilder let trailing: () -> Trailing

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        if let subtitle {
          Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 12)
      trailing()
    }
  }
}

private struct SettingsToggleRow: View {
  let title: String
  var subtitle: String? = nil
  @Binding var isOn: Bool
  var disabled = false

  var body: some View {
    SettingsRow(title: title, subtitle: subtitle) {
      Toggle("", isOn: $isOn)
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(disabled)
        .accessibilityLabel(title)
    }
  }
}

private struct AboutRow: View {
  let title: String
  let value: String
  var badge: String? = nil

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.76)).frame(width: 72, alignment: .leading)
      Text(value).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary).monospacedDigit().textSelection(.enabled)
      if let badge {
        Text(badge)
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(.white)
          .padding(.horizontal, 5)
          .padding(.vertical, 1.5)
          .background(Capsule().fill(Color.red))
      }
      Spacer(minLength: 0)
    }
  }
}


// MARK: - 节点测速设置

@MainActor
private final class NodeTestSettingsModel: ObservableObject {
  @Published var url = ""
  @Published var timeout = ""
  @Published var errorMessage: String?
  @Published var loaded = false
}

private struct NodeTestSettingsCard: View {
  @EnvironmentObject private var store: CoreStore
  @StateObject private var model = NodeTestSettingsModel()

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center) {
        VStack(alignment: .leading, spacing: 2) {
          Text("节点测速").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        }
        Spacer()
        Button("保存测速设置") { save() }.buttonStyle(.bordered).controlSize(.small)
      }
      HStack(spacing: 10) {
        Text("测速网址").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.78)).frame(width: 64, alignment: .leading)
        TextField(NodeLatencyDefaults.url, text: $model.url).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
      }
      HStack(spacing: 10) {
        Text("超时（毫秒）").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.78)).frame(width: 84, alignment: .leading)
        TextField(String(NodeLatencyDefaults.timeoutMs), text: $model.timeout).textFieldStyle(.roundedBorder).frame(width: 110).monospacedDigit()
        Text("范围 1000–30000；留空网址恢复默认").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1)
        Spacer(minLength: 0)
      }
      if let error = model.errorMessage {
        NodexNotice(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange, onDismiss: { model.errorMessage = nil })
      }
    }
    .nodexCard()
    .onAppear {
      guard !model.loaded else { return }
      model.url = store.latencyTestURL
      model.timeout = String(store.latencyTestTimeoutMs)
      model.loaded = true
    }
  }

  private func save() {
    if let error = store.saveNodeTestSettings(url: model.url, timeout: model.timeout) {
      model.errorMessage = error
    } else {
      model.errorMessage = nil
      model.url = store.latencyTestURL
      model.timeout = String(store.latencyTestTimeoutMs)
    }
  }
}

/// `logs.configure` 的载荷与回读结果：三个字段均可选，空载荷即只读当前值。
private struct NativeLogSettings: Decodable {
  var enabled: Bool?
  var level: String?
  var retention: Int?

  init(enabled: Bool? = nil, level: String? = nil, retention: Int? = nil) {
    self.enabled = enabled
    self.level = level
    self.retention = retention
  }
}

/// 日志写入设置模型：读取与修改内核配置，乐观更新失败时回滚本地值。
@MainActor
private final class LogWriteSettingsModel: ObservableObject {
  @Published private(set) var settingsLoaded = false
  @Published var writeEnabled = true
  @Published var writeLevel = "info"
  @Published var writeRetention = 256
  // 滑杆拖动中的草稿值放在模型上，松手才下发，避免拖动期间反复请求。
  @Published var retentionDragging = false
  @Published var retentionDraft = 256.0
  @Published private(set) var settingsError: String?

  func load() async {
    do {
      if let result = try await configure([:]) {
        apply(result)
      }
      settingsLoaded = true
      settingsError = nil
    } catch {
      settingsError = "读取日志写入设置失败：\(error.localizedDescription)"
    }
  }

  func setWriteEnabled(_ on: Bool) {
    writeEnabled = on
    Task { await persist(["enabled": on]) }
  }

  func setLevel(_ level: String) {
    writeLevel = level
    Task { await persist(["level": level]) }
  }

  func setRetention(_ value: Int) {
    let clamped = min(max(value, 30), 256)
    writeRetention = clamped
    Task { await persist(["retention": clamped]) }
  }

  private func persist(_ payload: [String: Any]) async {
    let previous = NativeLogSettings(enabled: writeEnabled, level: writeLevel, retention: writeRetention)
    do {
      if let result = try await configure(payload) {
        apply(result)
      }
      settingsError = nil
    } catch {
      // 乐观更新失败时回滚本地值，避免界面显示与内核实际状态不一致。
      apply(previous)
      settingsError = "保存日志写入设置失败：\(error.localizedDescription)"
    }
  }

  private func apply(_ result: NativeLogSettings) {
    if let enabled = result.enabled { writeEnabled = enabled }
    if let level = result.level { writeLevel = level }
    if let retention = result.retention { writeRetention = retention }
  }

  private func configure(_ payload: [String: Any]) async throws -> NativeLogSettings? {
    let raw = try await NodexVPNController.shared.request("logs.configure", payload)
    guard let dict = raw as? [String: Any] else { return nil }
    let data = try JSONSerialization.data(withJSONObject: dict)
    return try JSONDecoder().decode(NativeLogSettings.self, from: data)
  }
}

/// 通用页的「日志写入」卡片：与数据清理卡片相邻，统一在此管理运行日志记录行为。
private struct LogWriteSettingsCard: View {
  @StateObject private var model = LogWriteSettingsModel()

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      SettingsToggleRow(
        title: "写入运行日志",
        subtitle: "关闭后内核不再记录任何运行日志",
        isOn: Binding(get: { model.writeEnabled }, set: { model.setWriteEnabled($0) }),
        disabled: !model.settingsLoaded
      )
      Divider().opacity(0.4)
      SettingsRow(title: "写入等级", subtitle: "低于所选等级的日志不会写入") {
        Picker("写入等级", selection: Binding(
          get: { model.writeLevel },
          set: { model.setLevel($0) }
        )) {
          Text("调试").tag("debug")
          Text("信息").tag("info")
          Text("警告").tag("warning")
          Text("错误").tag("error")
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .fixedSize()
        .disabled(!model.settingsLoaded)
      }
      Divider().opacity(0.4)
      SettingsRow(title: "保留条数", subtitle: "超出后自动淘汰时间最前的日志（30～256 条）") {
        Slider(value: Binding(
          get: { model.retentionDragging ? model.retentionDraft : Double(model.writeRetention) },
          set: { model.retentionDraft = $0 }
        ), in: 30...256, step: 1) { editing in
          model.retentionDragging = editing
          if !editing { model.setRetention(Int(model.retentionDraft)) }
        }
        .frame(maxWidth: 180)
        .disabled(!model.settingsLoaded)
        Text("\(Int(model.retentionDragging ? model.retentionDraft : Double(model.writeRetention))) 条")
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(.primary.opacity(0.82))
          .monospacedDigit()
          .frame(minWidth: 42, alignment: .trailing)
      }
      if let error = model.settingsError {
        NodexNotice(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange)
      }
    }
    .nodexCard()
    .task { await model.load() }
  }
}
