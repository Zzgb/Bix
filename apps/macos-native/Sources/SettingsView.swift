import AppKit
import Combine
import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
  case menuBar
  case general
  case about

  var id: String { rawValue }

  var title: String {
    switch self {
    case .menuBar: return "菜单栏"
    case .general: return "通用"
    case .about: return "关于"
    }
  }

  var symbol: String {
    switch self {
    case .menuBar: return "menubar.rectangle"
    case .general: return "gearshape.fill"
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
              if model.section == .general { await store.refreshTrafficRetention() }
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
    case .about: aboutSection
    }
  }

  /// 菜单栏：信息显示 + 快捷入口合并为一组。
  private var menuSection: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 12) {
        Text("显示信息").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
        VStack(alignment: .leading, spacing: 14) {
          SettingsToggleRow(title: "实时速率", isOn: $prefs.showRates)
          SettingsToggleRow(title: "今日流量", isOn: $prefs.showTodayTraffic)
          SettingsToggleRow(title: "订阅流量与到期", isOn: $prefs.showSubscriptionUsage)
          SettingsToggleRow(title: "当前策略", isOn: $prefs.showPolicyGroup)
          HStack(alignment: .center, spacing: 14) {
            Text("活跃连接").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
            Spacer(minLength: 12)
            Picker("活跃连接", selection: $prefs.menuConnectionsMode) {
              Text("关闭").tag("off")
              Text("活跃连接数").tag("count")
              Text("活跃连接列表").tag("list")
            }
            .labelsHidden().pickerStyle(.menu).frame(width: 132).controlSize(.small)
          }
          if prefs.menuConnectionsMode == "list" {
            HStack(alignment: .center, spacing: 14) {
              Text("列表条数").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
              Spacer(minLength: 12)
              Picker("列表条数", selection: $prefs.menuConnectionsCount) {
                Text("1 条").tag(1)
                Text("3 条").tag(3)
                Text("5 条").tag(5)
              }
              .labelsHidden().pickerStyle(.segmented).frame(width: 172).controlSize(.small)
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
          SettingsToggleRow(title: "系统代理开关", subtitle: "需开启上一项", isOn: $prefs.showSystemProxySwitch)
          SettingsToggleRow(title: "TUN 模式开关", subtitle: "需开启上一项", isOn: $prefs.showTunSwitch)
          SettingsToggleRow(title: "自启动开关", subtitle: "需开启上一项", isOn: $prefs.showStartupSwitch)
          SettingsToggleRow(title: "复制终端代理命令", subtitle: "未开启 TUN 且已连接时显示", isOn: $prefs.showTerminalCommand)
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
        Picker("浏览器", selection: $model.browserBundle) {
          ForEach(model.installedBrowsers) { browser in Text(browser.name).tag(browser.bundleId) }
        }
        .labelsHidden().pickerStyle(.menu).frame(width: 150)
        Button("请求授权 / 重新授权") { store.requestBrowserAutomation(bundleId: model.browserBundle) }.buttonStyle(.bordered)
        Button("打开系统设置") {
          if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
          }
        }.buttonStyle(.bordered)
        Spacer(minLength: 0)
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
          subtitle: "到间隔自动刷新（含 Flybit 账号订阅）",
          isOn: Binding(get: { store.autoUpdateEnabled }, set: { store.setAutoUpdateEnabled($0) }),
          disabled: store.autoUpdateRunning
        )
        Divider().opacity(0.4)
        HStack(alignment: .center, spacing: 14) {
          VStack(alignment: .leading, spacing: 2) {
            Text("更新间隔").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          }
          Spacer()
          Picker("更新间隔", selection: Binding(get: { store.autoUpdateIntervalHours }, set: { store.setAutoUpdateIntervalHours($0) })) {
            Text("每 1 小时").tag(1)
            Text("每 3 小时").tag(3)
            Text("每 6 小时").tag(6)
            Text("每 12 小时").tag(12)
            Text("每 24 小时").tag(24)
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .frame(width: 140)
          .disabled(store.autoUpdateRunning || !store.autoUpdateEnabled)
        }
        Divider().opacity(0.4)
        HStack(alignment: .center, spacing: 14) {
          VStack(alignment: .leading, spacing: 2) {
            Text("立即更新全部订阅").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          }
          Spacer()
          if store.autoUpdateRunning { ProgressView().controlSize(.small) }
          Button(store.autoUpdateRunning ? "正在更新…" : "立即检查更新") { store.checkSubscriptionsNow() }
            .buttonStyle(.borderedProminent)
            .disabled(store.autoUpdateRunning || store.busy || store.refreshingProfileId != nil)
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
        HStack(alignment: .center, spacing: 14) {
          VStack(alignment: .leading, spacing: 2) {
            Text("客户端 + 内核内存").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          }
          Spacer()
          Text(store.nativeFootprintBytes.map { nodexBytes(Int64($0)) } ?? "—")
            .font(.system(size: 18, weight: .semibold, design: .rounded)).foregroundStyle(.primary).monospacedDigit()
        }
        Divider().opacity(0.4)
        SettingsToggleRow(
          title: "自动内存保护",
          subtitle: "超过 180MB 清理缓存，超过 300MB 断开较早连接",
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

      // 3.5 连接分页、统计保存时长与数据清理
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .center, spacing: 14) {
          VStack(alignment: .leading, spacing: 2) {
            Text("活跃连接每页条数").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          }
          Spacer(minLength: 12)
          Picker("活跃连接每页条数", selection: Binding(get: { store.connectionsPageSize }, set: { store.setConnectionsPageSize($0) })) {
            Text("5 条").tag(5)
            Text("10 条").tag(10)
          }
          .pickerStyle(.segmented).labelsHidden().frame(width: 156)
        }
        Divider().opacity(0.4)
        HStack(alignment: .center, spacing: 14) {
          VStack(alignment: .leading, spacing: 2) {
            Text("统计记录保存时长").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          }
          Spacer(minLength: 12)
          Picker("统计记录保存时长", selection: Binding(get: { store.trafficRetentionDays }, set: { store.setTrafficRetentionDays($0) })) {
            ForEach([7, 30, 90, 180], id: \.self) { days in Text("\(days) 天").tag(days) }
            if !([7, 30, 90, 180].contains(store.trafficRetentionDays)) {
              Text("\(store.trafficRetentionDays) 天").tag(store.trafficRetentionDays)
            }
          }
          .labelsHidden().pickerStyle(.menu).frame(width: 130).disabled(store.busy)
        }
        Divider().opacity(0.4)
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 2) {
            Text("数据清理").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          }
          Spacer(minLength: 12)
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
      .nodexCard()

      // 4. 外观与窗口
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .center, spacing: 14) {
          VStack(alignment: .leading, spacing: 2) {
            Text("外观模式").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          }
          Spacer(minLength: 12)
          Picker("外观模式", selection: $prefs.appearanceMode) {
            Text("跟随系统").tag("system")
            Text("浅色").tag("light")
            Text("深色").tag("dark")
          }
          .pickerStyle(.segmented).labelsHidden().frame(width: 230)
        }
        Divider().opacity(0.4)
        SettingsToggleRow(title: "主窗口隐藏时隐藏 Dock 图标", isOn: $prefs.hideDockIconWhenWindowHidden)
      }
      .nodexCard()

      // 5. 浏览器自动化权限（高级权限项放最后）
      browserAutomationCard
    }
  }

  private var aboutSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      AboutRow(title: "客户端", value: "Bix · 越过边界，隐去来路")
      AboutRow(title: "版本", value: versionText, badge: updateChecker.updateAvailable ? "NEW" : nil)
      AboutRow(title: "内核", value: store.snapshot?.coreVersion ?? "未获取")
      Divider().opacity(0.4).padding(.vertical, 4)
      HStack(spacing: 12) {
        Text("检查更新").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Spacer(minLength: 12)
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
      HStack(alignment: .center, spacing: 12) {
        Text("自动检测更新").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Spacer(minLength: 12)
        Toggle("", isOn: Binding(get: { updateChecker.autoCheckEnabled }, set: { updateChecker.autoCheckEnabled = $0 }))
          .labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityLabel("自动检测更新")
      }
      if updateChecker.autoCheckEnabled {
        HStack(alignment: .center, spacing: 12) {
          Text("检测间隔").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
          Spacer(minLength: 12)
          Picker("检测间隔", selection: Binding(get: { updateChecker.intervalHours }, set: { updateChecker.intervalHours = $0 })) {
            ForEach(UpdateChecker.intervalOptions, id: \.self) { hours in
              Text(hours == 24 ? "每 24 小时（默认）" : "每 \(hours) 小时").tag(hours)
            }
          }
          .labelsHidden().pickerStyle(.menu).frame(width: 158)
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

private struct SettingsToggleRow: View {
  let title: String
  var subtitle: String? = nil
  @Binding var isOn: Bool
  var disabled = false

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        if let subtitle {
          Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 12)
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
