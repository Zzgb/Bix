import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum RulesTab: String, CaseIterable, Identifiable {
  case custom
  case final
  case test

  var id: String { rawValue }
  var title: String {
    switch self {
    case .custom: return "配置规则"
    case .final: return "最终规则"
    case .test: return "规则测试"
    }
  }
}

@MainActor
private final class RulesViewModel: ObservableObject {
  @Published var tab: RulesTab = .custom
  @Published var query: String = ""
  @Published var editor: RuleEditorRequest?
  @Published var showingImport = false
  @Published var finalPage = 0
  @Published var traceHost = ""
  @Published var traceResult: NativeRuleTraceResult?
  @Published var traceError: String?
  @Published var tracing = false
}

struct RuleEditorRequest: Identifiable {
  let id = UUID()
  let rule: NativeCustomRule
  let context: RuleDraftContext?
  let isNew: Bool
}

struct RuleTypeOption: Identifiable {
  let id: String
  let label: String
  let placeholder: String
  let guide: String

  static let all: [RuleTypeOption] = [
    RuleTypeOption(id: "DOMAIN", label: "域名（完整匹配）", placeholder: "example.com",
      guide: "只命中与填写值完全相同的域名；例：www.google.com 不覆盖 google.com 和 mail.google.com"),
    RuleTypeOption(id: "DOMAIN-SUFFIX", label: "域名后缀（含所有子域，最常用）", placeholder: "example.com",
      guide: "命中填写值及其全部子域；例：google.com 同时覆盖 www.google.com、mail.google.com，但不含 notgoogle.com"),
    RuleTypeOption(id: "DOMAIN-KEYWORD", label: "域名关键字（包含即命中）", placeholder: "example",
      guide: "域名包含关键字即命中；例：google 命中 google.com、googleapis.com，注意可能误伤无关网站"),
    RuleTypeOption(id: "IP-CIDR", label: "IPv4 网段（CIDR）", placeholder: "192.168.0.0/16",
      guide: "按目标 IPv4 网段匹配；例：10.0.0.0/8 命中 10.x.x.x 全部，需连接已解析出 IP"),
    RuleTypeOption(id: "IP-CIDR6", label: "IPv6 网段（CIDR）", placeholder: "2001:db8::/32",
      guide: "按目标 IPv6 网段匹配；例：2001:db8::/32 命中 2001:db8: 开头的地址"),
    RuleTypeOption(id: "GEOIP", label: "GeoIP 国家/地区代码", placeholder: "CN",
      guide: "按目标 IP 所属国家/地区匹配；例：CN 命中解析到中国大陆的 IP"),
    RuleTypeOption(id: "GEOSITE", label: "GeoSite 站点分类", placeholder: "cn",
      guide: "内置站点分类合集；例：cn 覆盖分类库里全部中国大陆网站"),
    RuleTypeOption(id: "PROCESS-NAME", label: "进程名称（全名匹配）", placeholder: "Safari",
      guide: "按发起连接的进程名匹配，不分域名；例：Safari 覆盖其全部流量"),
    RuleTypeOption(id: "PROCESS-PATH", label: "进程路径（完整路径匹配）", placeholder: "/Applications/Safari.app/Contents/MacOS/Safari",
      guide: "按应用完整可执行路径精确匹配，不误伤同名程序；快捷添加 App 默认用它"),
    RuleTypeOption(id: "DST-PORT", label: "目标端口", placeholder: "443",
      guide: "按目标端口匹配；例：443 命中所有 HTTPS 流量"),
    RuleTypeOption(id: "NETWORK", label: "传输协议", placeholder: "tcp 或 udp",
      guide: "按传输协议匹配，只能填 tcp 或 udp"),
  ]

  static func placeholder(for type: String) -> String {
    all.first { $0.id == type }?.placeholder ?? "匹配内容"
  }

  static func guide(for type: String) -> String? {
    all.first { $0.id == type }?.guide
  }
}

/// 原生规则页（按用户要求精简为两页）：配置规则（本地自定义）+ 最终规则（合并顺序与实时命中）。
struct RulesView: View {
  @EnvironmentObject private var store: CoreStore
  @StateObject private var model = RulesViewModel()

  private static let finalPageSize = 60
  private var builtinTargets: [String] { ["DIRECT", "REJECT", "REJECT-DROP", "COMPATIBLE", "PASS"] }

  private var targetOptions: [String] {
    var list = store.isRunning ? store.groups.map(\.name) : store.offlineProjectedGroups.map(\.name)
    for name in builtinTargets where !list.contains(name) { list.append(name) }
    return list.isEmpty ? builtinTargets : list
  }

  private var defaultTarget: String { targetOptions.first { !builtinTargets.contains($0) } ?? "DIRECT" }
  private var effectiveRules: [NativeConfigRule] { store.effectiveRules }
  private var hitsByIndex: [Int: NativeRuleHit] {
    guard store.isRunning, store.liveRuleHits.count == effectiveRules.count else { return [:] }
    return Dictionary(uniqueKeysWithValues: store.liveRuleHits.map { ($0.index, $0) })
  }
  /// 启用的自定义规则按列表顺序排在最终规则最前面，其在最终规则里的序号就是命中索引。
  private var customRuleIndex: [String: Int] {
    var map: [String: Int] = [:]
    var index = 0
    for rule in store.activeCustomRules where rule.enabled && !rule.value.trimmingCharacters(in: .whitespaces).isEmpty {
      map[rule.id] = index
      index += 1
    }
    return map
  }
  private var normalizedQuery: String { model.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

  private var customRules: [NativeCustomRule] {
    let list = store.activeCustomRules
    guard !normalizedQuery.isEmpty else { return list }
    return list.filter { $0.raw.lowercased().contains(normalizedQuery) || $0.target.lowercased().contains(normalizedQuery) }
  }

  private var filteredFinalRules: [NativeConfigRule] {
    guard !normalizedQuery.isEmpty else { return effectiveRules }
    return effectiveRules.filter { $0.raw.lowercased().contains(normalizedQuery) || $0.type.lowercased().contains(normalizedQuery) || $0.target.lowercased().contains(normalizedQuery) }
  }

  private var finalPageCount: Int { max(1, Int(ceil(Double(filteredFinalRules.count) / Double(Self.finalPageSize)))) }
  private var safeFinalPage: Int { min(max(model.finalPage, 0), finalPageCount - 1) }
  private var pagedFinalRules: [NativeConfigRule] {
    let start = safeFinalPage * Self.finalPageSize
    return Array(filteredFinalRules.dropFirst(start).prefix(Self.finalPageSize))
  }

  var body: some View {
    PageScaffold(title: "规则") {
      notices
      if store.activeProfile == nil {
        // 自定义规则是用户级全局数据，不依赖订阅：没有订阅时仍可新增、导入、排序与开关。
        topBar
        if model.tab == .custom {
          searchBar
          customSection
        } else {
          NodexNotice(symbol: "tray", text: "最终规则与规则测试来自订阅配置，请先导入并连接订阅；自定义规则仍可正常管理。", tint: .secondary)
        }
      } else {
        topBar
        if model.tab != .test { searchBar }
        switch model.tab {
        case .custom: customSection
        case .final: finalSection
        case .test: ruleTestSection
        }
      }
    }
    .task(id: "\(store.activeProfileId ?? "")-\(store.activeProfile?.revision ?? "")-\(store.isRunning)-\(store.isInteractive)") {
      // 先让切页后的第一帧画出来，再处理可能较重的离线预览/规则解析，避免点击导航时卡一下。
      await Task.yield()
      store.ensureOfflinePreview()
      store.ensureConfigRules()
      consumePendingRuleRequests()
      guard store.isInteractive, store.isRunning else { return }
      while !Task.isCancelled, store.isInteractive, store.isRunning {
        await store.refreshRules()
        do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { break }
      }
    }
    .onChange(of: store.ruleDraftRequest?.id) { _, newValue in
      guard newValue != nil else { return }
      Task { @MainActor in consumePendingRuleRequests() }
    }
    .onChange(of: store.ruleEditRequest?.id) { _, newValue in
      guard newValue != nil else { return }
      Task { @MainActor in consumePendingRuleRequests() }
    }
    .onChange(of: model.query) { _, _ in model.finalPage = 0 }
    .sheet(item: $model.editor) { request in
      RuleEditorView(
        request: request,
        targets: targetOptions,
        onCancel: { model.editor = nil },
        onSave: { rules in
          guard let first = rules.first else { model.editor = nil; return }
          if request.isNew {
            if rules.count == 1 { store.addCustomRule(first) } else { store.addCustomRules(rules) }
          } else {
            store.updateCustomRule(first)
          }
          model.editor = nil
        }
      )
      .environmentObject(store)
    }
    .sheet(isPresented: $model.showingImport) {
      RuleImportSheet(targets: targetOptions, defaultTarget: defaultTarget, onCancel: { model.showingImport = false }, onImport: { rules in
        store.addCustomRules(rules)
        model.showingImport = false
      })
    }
  }

  private func consumePendingRuleRequests() {
    if let edit = store.consumeRuleEditRequest() {
      store.ensureOfflinePreview()
      model.tab = .custom
      model.editor = edit
      return
    }
    guard let context = store.consumeRuleDraftRequest() else { return }
    store.ensureOfflinePreview()
    var type = "DOMAIN-SUFFIX"
    var value = context.domains.first ?? ""
    if value.isEmpty {
      // 本地 App 优先完整可执行路径规则（PROCESS-PATH），比进程名更精确可靠。
      if let path = context.appPath, !path.isEmpty { type = "PROCESS-PATH"; value = path }
      else if let name = context.appName, !name.isEmpty { type = "PROCESS-NAME"; value = name }
    }
    let rule = NativeCustomRule(id: "routing-\(UUID().uuidString.lowercased())", type: type, value: value, target: defaultTarget, enabled: true, noResolve: nil)
    model.tab = .custom
    model.editor = RuleEditorRequest(rule: rule, context: context, isNew: true)
  }

  private func openNewRule() {
    store.ensureOfflinePreview()
    let rule = NativeCustomRule(id: "routing-\(UUID().uuidString.lowercased())", type: "DOMAIN-SUFFIX", value: "", target: defaultTarget, enabled: true, noResolve: nil)
    model.editor = RuleEditorRequest(rule: rule, context: nil, isNew: true)
  }

  private func openEditRule(_ rule: NativeCustomRule) {
    store.ensureOfflinePreview()
    model.editor = RuleEditorRequest(rule: rule, context: nil, isNew: false)
  }

  @ViewBuilder private var notices: some View {
    if let error = store.rulesError {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: "读取实时命中失败：\(error)", tint: .orange)
    }
  }

  private var topBar: some View {
    HStack(spacing: 12) {
      RulesTabCapsule(selected: model.tab) { next in model.tab = next }
      Spacer(minLength: 12)
      if model.tab == .custom {
        HStack(spacing: 8) {
          Button("导入规则…") { model.showingImport = true }.buttonStyle(.bordered)
          Button("新增规则") { openNewRule() }.buttonStyle(.borderedProminent)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .nodexCard(padding: 10)
  }

  private var searchBar: some View {
    HStack(spacing: 10) {
      Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.62))
      TextField("搜索规则类型、匹配内容或策略", text: $model.query).textFieldStyle(.plain).font(.system(size: 12.5))
      if !model.query.isEmpty {
        Button("清除") { model.query = "" }.buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.accentColor)
      }
      Text(countText).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.74)).monospacedDigit()
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    .nodexCard(padding: 0)
  }

  private var countText: String {
    switch model.tab {
    case .custom: return "显示 \(customRules.count) / \(store.activeCustomRules.count)"
    case .final:
      let total = filteredFinalRules.count
      guard total > 0 else { return "显示 0 / \(effectiveRules.count)" }
      let start = safeFinalPage * Self.finalPageSize + 1
      let end = min(total, start + Self.finalPageSize - 1)
      return "显示 \(start)–\(end) / \(total)"
    case .test: return ""
    }
  }

  // MARK: 规则测试（简化追踪：输入域名/IP，默认 TCP 443）

  private var ruleTestSection: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 12) {
        Text("输入域名、IP 或完整 URL（自动识别其中的主机名），测试它命中哪条最终规则、从哪个出口发出。").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary.opacity(0.78))
        HStack(spacing: 10) {
          TextField("例如 www.example.com、1.1.1.1 或 https://example.com/path", text: $model.traceHost)
            .textFieldStyle(.roundedBorder).font(.system(size: 13, design: .monospaced)).disabled(model.tracing)
          Button(model.tracing ? "正在测试…" : "测试") { runRuleTest() }
            .buttonStyle(.borderedProminent)
            .disabled(!store.isRunning || model.tracing || model.traceHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          if model.tracing { ProgressView().controlSize(.small) }
        }
        if !store.isRunning {
          NodexNotice(symbol: "info.circle", text: "连接后才能测试；测试使用当前运行中实际生效的最终规则。", tint: .secondary)
        }
      }
      .nodexCard()
      if let error = model.traceError {
        NodexNotice(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange, onDismiss: { model.traceError = nil })
      }
      if let result = model.traceResult { traceResultCard(result) }
    }
  }

  private func runRuleTest() {
    guard !model.tracing else { return }
    let host = model.traceHost.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !host.isEmpty else { return }
    model.tracing = true
    model.traceError = nil
    model.traceResult = nil
    Task {
      defer { model.tracing = false }
      do {
        model.traceResult = try await store.traceRule(host: host, port: 443, network: "tcp", process: "", processPath: "")
      } catch {
        if let native = error as? NodexNativeError { model.traceError = native.message }
        else if let importError = error as? SubscriptionImportError { model.traceError = importError.message }
        else { model.traceError = error.localizedDescription }
      }
    }
  }

  private func traceResultCard(_ result: NativeRuleTraceResult) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 24) {
        VStack(alignment: .leading, spacing: 2) {
          Text("出口策略").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.72))
          Text(result.outbound ?? "—").font(.system(size: 19, weight: .semibold, design: .rounded)).foregroundStyle(Color.accentColor).lineLimit(1)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text("链路").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.72))
          Text((result.chain ?? []).isEmpty ? "—" : (result.chain ?? []).joined(separator: " → ")).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
        }
        if let ip = result.resolvedIp, !ip.isEmpty {
          VStack(alignment: .leading, spacing: 2) {
            Text("解析 IP").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.72))
            Text(ip).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(.primary)
          }
        }
        Spacer(minLength: 0)
      }
      if let matched = result.matchedRule {
        HStack(spacing: 8) {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          Text(matched.index.map { "命中第 \($0 + 1) 条规则：" } ?? "命中规则：").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary)
          Text("\(matched.type ?? ""),\(matched.payload ?? "")").font(.system(size: 12.5, design: .monospaced)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
          Text("→ \(matched.adapter ?? "")").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
        }
      } else {
        Text("未命中具体规则（按默认策略处理）。").font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.8))
      }
    }
    .nodexCard()
  }

  // MARK: 配置规则（本地自定义）

  @ViewBuilder private var customSection: some View {
    if customRules.isEmpty {
      NodexNotice(symbol: "square.and.pencil", text: store.activeCustomRules.isEmpty ? "暂无自定义规则，可点右上角新增或导入。" : "没有匹配的规则。", tint: .secondary)
    } else {
      VStack(alignment: .leading, spacing: 10) {
        VStack(spacing: 0) {
          ForEach(Array(customRules.enumerated()), id: \.element.id) { position, rule in
            CustomRuleRow(
              rule: rule,
              hits: customRuleIndex[rule.id].flatMap { hitsByIndex[$0]?.hits },
              canMoveUp: position > 0,
              canMoveDown: position < customRules.count - 1,
              busy: store.busy || store.autoUpdateRunning,
              toggleAction: { enabled in store.setCustomRuleEnabled(rule.id, enabled: enabled) },
              editAction: { openEditRule(rule) },
              upAction: { store.moveCustomRule(rule.id, upward: true) },
              downAction: { store.moveCustomRule(rule.id, upward: false) },
              deleteAction: { store.deleteCustomRule(rule.id) }
            )
            if position < customRules.count - 1 { Divider().opacity(0.3).padding(.leading, 48) }
          }
        }
        .nodexCard(padding: 0)
        Text("启用的自定义规则按列表顺序优先于订阅规则匹配；修改后自动重连生效。")
          .font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.76))
      }
    }
  }

  // MARK: 最终规则（自定义 + 订阅规则，分页）

  @ViewBuilder private var finalSection: some View {
    if filteredFinalRules.isEmpty {
      NodexNotice(symbol: "list.bullet", text: effectiveRules.isEmpty ? "当前订阅配置中没有可展示的规则。" : "没有匹配的规则。", tint: .secondary)
    } else {
      VStack(alignment: .leading, spacing: 10) {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(pagedFinalRules.enumerated()), id: \.element.id) { position, rule in
            finalRuleRow(rule)
            if position < pagedFinalRules.count - 1 { Divider().opacity(0.3).padding(.leading, 58) }
          }
        }
        .nodexCard(padding: 0)
        if finalPageCount > 1 {
          PagerBar(page: safeFinalPage, pageCount: finalPageCount, onPrev: { model.finalPage = max(0, safeFinalPage - 1) }, onNext: { model.finalPage = min(finalPageCount - 1, safeFinalPage + 1) })
        }
      }
    }
  }

  private func isEffectiveRuleEnabled(_ rule: NativeConfigRule) -> Bool {
    if store.isRunning, let hit = hitsByIndex[rule.id] { return hit.disabled != true }
    return !store.savedDisabledRuleIndices.contains(rule.id)
  }

  private func finalRuleRow(_ rule: NativeConfigRule) -> some View {
    let hit = hitsByIndex[rule.id]
    return HStack(alignment: .center, spacing: 10) {
      Text(String(rule.id + 1)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.primary.opacity(0.56)).frame(width: 34, alignment: .trailing)
      Text(rule.type.isEmpty ? "RULE" : rule.type)
        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.accentColor)
        .padding(.horizontal, 7).padding(.vertical, 2).background(Color.accentColor.opacity(0.13), in: Capsule())
        .frame(minWidth: 72, alignment: .leading)
      VStack(alignment: .leading, spacing: 1) {
        Text(rule.value).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
        if !rule.target.isEmpty {
          Text("→ \(rule.target)").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1).truncationMode(.middle)
        }
      }
      Spacer(minLength: 8)
      if let hit, store.isRunning {
        Text("命中 \(hit.hits ?? "0")").font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.78)).monospacedDigit().frame(minWidth: 64, alignment: .trailing)
      }
      Toggle("", isOn: Binding(get: { isEffectiveRuleEnabled(rule) }, set: { next in store.setRuleEnabled(index: rule.id, enabled: next) }))
        .labelsHidden().toggleStyle(.switch).controlSize(.small)
        .disabled(!store.isRunning || hitsByIndex.isEmpty || store.busy)
        .accessibilityLabel("启用规则 \(rule.id + 1)")
    }
    .padding(.horizontal, 14).padding(.vertical, 8)
  }
}

private struct RulesTabCapsule: View {
  let selected: RulesTab
  let onSelect: (RulesTab) -> Void

  var body: some View {
    HStack(spacing: 2) {
      ForEach(RulesTab.allCases) { tab in
        Button(action: { onSelect(tab) }) {
          Text(tab.title)
            .font(.system(size: 12.5, weight: selected == tab ? .semibold : .medium))
            .foregroundStyle(selected == tab ? Color.white : Color.primary)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .background(Capsule().fill(selected == tab ? Color.accentColor : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected == tab ? .isSelected : [])
      }
    }
    .padding(3)
    .background(Capsule().fill(Color.primary.opacity(0.065)))
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
  }
}

// MARK: - 规则行与分页

private struct CustomRuleRow: View {
  let rule: NativeCustomRule
  let hits: String?
  let canMoveUp: Bool
  let canMoveDown: Bool
  let busy: Bool
  let toggleAction: (Bool) -> Void
  let editAction: () -> Void
  let upAction: () -> Void
  let downAction: () -> Void
  let deleteAction: () -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Toggle("", isOn: Binding(get: { rule.enabled }, set: { toggleAction($0) }))
        .labelsHidden().toggleStyle(.switch).controlSize(.small)
        .disabled(busy).accessibilityLabel("启用自定义规则")
      Text(rule.type)
        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.accentColor)
        .padding(.horizontal, 7).padding(.vertical, 2).background(Color.accentColor.opacity(0.13), in: Capsule())
        .frame(minWidth: 72, alignment: .leading)
      VStack(alignment: .leading, spacing: 1) {
        Text(rule.value).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
        Text("→ \(rule.target)\(rule.noResolve == true ? " · no-resolve" : "")").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1)
      }
      Spacer(minLength: 8)
      if let hits {
        Text("命中 \(hits)")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.primary.opacity(0.78))
          .monospacedDigit()
          .frame(minWidth: 64, alignment: .trailing)
      }
      HStack(spacing: 5) {
        Button(action: upAction) { Image(systemName: "arrow.up") }.buttonStyle(.bordered).controlSize(.small).disabled(busy || !canMoveUp).accessibilityLabel("上移规则").help("上移")
        Button(action: downAction) { Image(systemName: "arrow.down") }.buttonStyle(.bordered).controlSize(.small).disabled(busy || !canMoveDown).accessibilityLabel("下移规则").help("下移")
        Button("编辑") { editAction() }.buttonStyle(.bordered).controlSize(.small).disabled(busy)
        Button("删除") { deleteAction() }.buttonStyle(.bordered).controlSize(.small).disabled(busy)
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 9)
  }
}

private func ruleTargetLabel(_ name: String) -> String {
  switch name {
  case "DIRECT": return "DIRECT · 直连（不经过代理）"
  case "REJECT": return "REJECT · 拒绝（阻断连接）"
  case "REJECT-DROP": return "REJECT-DROP · 拒绝并静默丢弃"
  case "COMPATIBLE": return "COMPATIBLE · 兼容模式"
  case "PASS": return "PASS · 透传给后续规则"
  default: return "\(name) · 策略组（按该组当前选择转发）"
  }
}

private struct PagerBar: View {
  let page: Int
  let pageCount: Int
  let onPrev: () -> Void
  let onNext: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Spacer()
      Button("上一页") { onPrev() }.buttonStyle(.bordered).controlSize(.small).disabled(page <= 0)
      Text("第 \(page + 1) / \(pageCount) 页").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary).monospacedDigit()
      Button("下一页") { onNext() }.buttonStyle(.bordered).controlSize(.small).disabled(page >= pageCount - 1)
      Spacer()
    }
    .padding(.vertical, 2)
  }
}

// MARK: - 规则编辑器（普通规则 / 内置规则集批量展开）

@MainActor
private final class RuleEditorModel: ObservableObject {
  @Published var type: String
  @Published var value: String
  @Published var target: String
  @Published var enabled: Bool
  @Published var noResolve: Bool
  @Published var notifyOnHit: Bool
  @Published var notifyIntervalText: String
  @Published var notifyText: String
  @Published var builtinSetId: String

  init(request: RuleEditorRequest) {
    type = request.rule.type
    value = request.rule.value
    target = request.rule.target
    enabled = request.rule.enabled
    noResolve = request.rule.noResolve == true
    notifyOnHit = request.rule.notify == true
    notifyIntervalText = String(request.rule.effectiveNotifyInterval)
    notifyText = request.rule.notifyText ?? ""
    builtinSetId = BuiltInRuleSets.all.first?.id ?? ""
  }
}

private struct RuleEditorView: View {
  let request: RuleEditorRequest
  let targets: [String]
  let onCancel: () -> Void
  let onSave: ([NativeCustomRule]) -> Void
  @StateObject private var model: RuleEditorModel

  init(request: RuleEditorRequest, targets: [String], onCancel: @escaping () -> Void, onSave: @escaping ([NativeCustomRule]) -> Void) {
    self.request = request
    self.targets = targets
    self.onCancel = onCancel
    self.onSave = onSave
    _model = StateObject(wrappedValue: RuleEditorModel(request: request))
  }

  private var trimmedValue: String { model.value.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var isBuiltinSet: Bool { model.type == NativeCustomRule.builtInRuleSetType }
  private var selectedSet: BuiltInRuleSet? { BuiltInRuleSets.set(id: model.builtinSetId) }
  private var valid: Bool {
    let targetOK = !model.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if isBuiltinSet { return targetOK && selectedSet != nil }
    return !trimmedValue.isEmpty && targetOK
  }
  private var supportsNoResolve: Bool { ["IP-CIDR", "IP-CIDR6", "GEOIP", "GEOSITE"].contains(model.type) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(request.isNew ? (request.context == nil ? "新增规则" : "快捷添加规则") : "编辑规则")
        .font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.primary)
      if let context = request.context { quickAddContext(context) }
      VStack(alignment: .leading, spacing: 12) {
        editorField("匹配模式") {
          Picker("匹配模式", selection: $model.type) {
            ForEach(RuleTypeOption.all) { option in Text("\(option.label)（\(option.id)）").tag(option.id) }
            if request.isNew {
              Text("内置规则集（批量展开为单条规则）").tag(NativeCustomRule.builtInRuleSetType)
            }
            if !RuleTypeOption.all.contains(where: { $0.id == model.type }) && model.type != NativeCustomRule.builtInRuleSetType {
              Text(model.type).tag(model.type)
            }
          }
          .labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
        }
        if !isBuiltinSet, let guide = RuleTypeOption.guide(for: model.type) {
          Text("匹配说明：\(guide)")
            .font(.system(size: 11.5))
            .foregroundStyle(.primary.opacity(0.74))
            .fixedSize(horizontal: false, vertical: true)
        }
        if isBuiltinSet {
          editorField("内置规则集") {
            Picker("内置规则集", selection: $model.builtinSetId) {
              ForEach(BuiltInRuleSets.all) { set in
                Text("\(set.title) · \(set.category)（\(set.domains.count) 个域名）").tag(set.id)
              }
            }
            .labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
          }
          if let set = selectedSet {
            Text("包含域名：" + set.domains.joined(separator: "、")).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.primary.opacity(0.78)).fixedSize(horizontal: false, vertical: true)
          }
        } else {
          editorField("匹配内容") {
            TextField(RuleTypeOption.placeholder(for: model.type), text: $model.value)
              .textFieldStyle(.roundedBorder).font(.system(size: 12.5, design: .monospaced))
          }
          if model.type == "PROCESS-PATH" || model.type == "PROCESS-NAME" {
            Text(model.type == "PROCESS-PATH" ? "预填已使用完整可执行文件路径；也可以改为进程名全名匹配（PROCESS-NAME）。" : "按应用进程全名匹配，例如 Safari。")
              .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72))
          }
        }
        editorField("目标策略") {
          Picker("目标策略", selection: $model.target) {
            ForEach(targets, id: \.self) { name in Text(targetLabel(name)).tag(name) }
            if !targets.contains(model.target) { Text(targetLabel(model.target)).tag(model.target) }
          }
          .labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
        }
        Text("目标策略说明：\(targetLabel(model.target))").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72))
        Toggle("命中时通知", isOn: $model.notifyOnHit)
          .toggleStyle(.checkbox).font(.system(size: 12.5)).foregroundStyle(.primary)
        if model.notifyOnHit {
          HStack(spacing: 8) {
            Text("通知间隔").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.76))
            TextField("60", text: $model.notifyIntervalText)
              .textFieldStyle(.roundedBorder)
              .font(.system(size: 12, design: .monospaced))
              .frame(width: 64)
              .multilineTextAlignment(.trailing)
            Text("秒 · 最低 1 秒，命中轮询频率与此间隔一致；间隔内多次命中只提醒一次")
              .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.62))
          }
          VStack(alignment: .leading, spacing: 3) {
            TextField("通知内容（可选）", text: $model.notifyText)
              .textFieldStyle(.roundedBorder)
              .font(.system(size: 12))
            Text("留空使用默认文案“命中 规则 → 目标”，多条规则可各自定制")
              .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.62))
          }
        }
        if supportsNoResolve {
          Toggle("仅匹配已知 IP（no-resolve，不触发 DNS 解析）", isOn: $model.noResolve).toggleStyle(.checkbox).font(.system(size: 12.5)).foregroundStyle(.primary)
        }
        Toggle("启用规则", isOn: $model.enabled).toggleStyle(.checkbox).font(.system(size: 12.5)).foregroundStyle(.primary)
      }
      Text(previewText).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("取消") { onCancel() }.buttonStyle(.bordered)
        Button(saveButtonTitle) { onSave(buildRules()) }.buttonStyle(.borderedProminent).disabled(!valid)
      }
    }
    .padding(22)
    .frame(width: 640)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var saveButtonTitle: String {
    if request.isNew { return isBuiltinSet ? "添加全部规则并生效" : "添加并生效" }
    return "保存并生效"
  }

  private var previewText: String {
    let target = model.target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "DIRECT" : model.target
    if isBuiltinSet, let set = selectedSet {
      return "将添加 \(set.domains.count) 条 DOMAIN-SUFFIX 规则 → \(target)，每条都会作为独立自定义规则出现，可单独编辑、排序和开关。"
    }
    let valueText = trimmedValue.isEmpty ? RuleTypeOption.placeholder(for: model.type) : trimmedValue
    return "规则预览：\(model.type),\(valueText),\(target)" + (supportsNoResolve && model.noResolve ? ",no-resolve" : "") + "。新增或修改的本地规则会在启动/重连时优先于订阅规则生效。"
  }

  private func buildRules() -> [NativeCustomRule] {
    let target = model.target.trimmingCharacters(in: .whitespacesAndNewlines)
    if isBuiltinSet, let set = selectedSet {
      return set.domains.map { domain in
        NativeCustomRule(id: "routing-\(UUID().uuidString.lowercased())", type: "DOMAIN-SUFFIX", value: domain, target: target, enabled: model.enabled, noResolve: nil)
      }
    }
    var rule = request.rule
    rule.type = model.type
    rule.value = trimmedValue
    rule.target = target
    rule.enabled = model.enabled
    rule.noResolve = supportsNoResolve && model.noResolve ? true : nil
    rule.notify = model.notifyOnHit ? true : nil
    rule.notifyInterval = model.notifyOnHit ? max(1, Int(model.notifyIntervalText.trimmingCharacters(in: .whitespaces)) ?? request.rule.effectiveNotifyInterval) : nil
    let notifyText = model.notifyText.trimmingCharacters(in: .whitespacesAndNewlines)
    rule.notifyText = model.notifyOnHit && !notifyText.isEmpty ? notifyText : nil
    return [rule]
  }

  private func targetLabel(_ name: String) -> String { ruleTargetLabel(name) }

  @ViewBuilder private func quickAddContext(_ context: RuleDraftContext) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if let appName = context.appName, !appName.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: "app.fill").font(.system(size: 12)).foregroundStyle(Color.accentColor)
          Text("前台应用：\(appName)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary)
          Spacer()
          if let path = context.appPath, !path.isEmpty {
            Button("按完整路径（推荐）") { model.type = "PROCESS-PATH"; model.value = path }.buttonStyle(.borderedProminent).controlSize(.small)
          }
          Button("按进程全名") { model.type = "PROCESS-NAME"; model.value = appName }.buttonStyle(.bordered).controlSize(.small)
        }
      }
      if !context.domains.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("最近的浏览器访问域名（可能包含后台请求，请选择）：").font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.8))
          HStack(spacing: 6) {
            ForEach(context.domains, id: \.self) { domain in
              Button(domain) { model.type = "DOMAIN-SUFFIX"; model.value = domain }.buttonStyle(.bordered).controlSize(.small)
            }
          }
          Text("可把匹配模式改为完整域名 / 关键字等。").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72))
        }
      }
      if context.appName == nil && context.domains.isEmpty {
        Text("未检测到可预填的前台应用或浏览器域名，可直接手动填写规则。").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.76))
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(NodexTheme.cardBackground))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(NodexTheme.cardBorder, lineWidth: 1))
  }

  private func editorField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
      content()
    }
  }
}

// MARK: - 自定义规则导入（本地文件 / 远端链接）

@MainActor
private final class RuleImportModel: ObservableObject {
  @Published var source: String = "local" // local / remote
  @Published var remoteURL = ""
  @Published var fileName: String?
  @Published var parsed: [NativeCustomRule] = []
  @Published var overrideTarget: String = ""
  @Published var busy = false
  @Published var errorMessage: String?
  @Published var notice: String?
}

private struct RuleImportSheet: View {
  let targets: [String]
  let defaultTarget: String
  let onCancel: () -> Void
  let onImport: ([NativeCustomRule]) -> Void
  @StateObject private var model = RuleImportModel()

  private var finalRules: [NativeCustomRule] {
    let override = model.overrideTarget.trimmingCharacters(in: .whitespacesAndNewlines)
    return model.parsed.map { rule in
      var copy = rule
      if !override.isEmpty { copy.target = override }
      else if copy.target.isEmpty { copy.target = defaultTarget }
      return copy
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("导入自定义规则").font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.primary)
      Picker("来源", selection: $model.source) {
        Text("本地文件").tag("local")
        Text("远端链接").tag("remote")
      }
      .pickerStyle(.segmented).labelsHidden().frame(width: 260).disabled(model.busy)
      if model.source == "local" {
        HStack(spacing: 10) {
          Button("选择规则文件…") { pickLocalFile() }.buttonStyle(.borderedProminent).disabled(model.busy)
          Text(model.fileName ?? "支持 .yaml/.yml/.txt/.list/.conf：完整规则如 DOMAIN-SUFFIX,example.com,Proxy，或省略目标、域名列表（+.example.com / example.com）").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.76)).lineLimit(2)
        }
      } else {
        VStack(alignment: .leading, spacing: 6) {
          TextField("https://example.com/rules.list", text: $model.remoteURL).textFieldStyle(.roundedBorder).disabled(model.busy)
          Button(model.busy ? "正在下载…" : "下载并解析") { fetchRemote() }.buttonStyle(.borderedProminent)
            .disabled(model.busy || model.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          Text("支持规则文本、YAML rules/payload 片段、省略目标的规则行或域名列表；只解析文本、不执行其中内容。").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72))
        }
      }
      HStack(alignment: .center, spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("统一目标策略").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
          Text("留空则沿用文件内目标；缺少目标的规则使用 \(defaultTarget)").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72))
        }
        Spacer()
        Picker("统一目标策略", selection: $model.overrideTarget) {
          Text("沿用文件内目标").tag("")
          ForEach(targets, id: \.self) { name in Text(ruleTargetLabel(name)).tag(name) }
        }.labelsHidden().pickerStyle(.menu).frame(width: 220).disabled(model.busy)
      }
      if let error = model.errorMessage { NodexNotice(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange) }
      if let notice = model.notice { NodexNotice(symbol: "checkmark.circle.fill", text: notice, tint: .green) }
      if !finalRules.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("解析结果：\(finalRules.count) 条规则，将全部作为独立自定义规则添加").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
          ForEach(Array(finalRules.prefix(4).enumerated()), id: \.offset) { _, rule in
            Text(rule.raw).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.primary.opacity(0.78)).lineLimit(1).truncationMode(.middle)
          }
          if finalRules.count > 4 { Text("… 其余 \(finalRules.count - 4) 条将在导入后按顺序显示").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72)) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(NodexTheme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(NodexTheme.cardBorder, lineWidth: 1))
      }
      HStack {
        Spacer()
        Button("取消") { onCancel() }.buttonStyle(.bordered)
        Button("导入 \(finalRules.count) 条规则") { onImport(finalRules) }.buttonStyle(.borderedProminent).disabled(model.busy || finalRules.isEmpty)
      }
    }
    .padding(22)
    .frame(width: 620)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private func parseAndStore(_ text: String, label: String) {
    guard text.utf8.count <= 5 * 1024 * 1024 else { model.errorMessage = "规则文件过大（超过 5MB）"; model.parsed = []; return }
    let parsed = NativeCustomRulesImportParser.parse(text)
    model.parsed = parsed
    if parsed.isEmpty {
      model.errorMessage = "未从「\(label)」识别到可导入的规则（支持完整规则行、省略目标的规则行或域名列表）"
      model.notice = nil
    } else {
      model.errorMessage = nil
      model.notice = "已解析 \(parsed.count) 条规则"
    }
  }

  private func pickLocalFile() {
    let panel = NSOpenPanel()
    panel.title = "选择自定义规则文件"
    panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [UTType(filenameExtension: "yaml"), UTType(filenameExtension: "yml"), UTType(filenameExtension: "txt"), UTType(filenameExtension: "list"), UTType(filenameExtension: "conf"), .plainText].compactMap { $0 }
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let data = try Data(contentsOf: url)
      model.fileName = url.lastPathComponent
      guard let text = String(data: data, encoding: .utf8) else { model.errorMessage = "无法读取文件：不是 UTF-8 文本"; return }
      parseAndStore(text, label: url.lastPathComponent)
    } catch {
      model.errorMessage = "读取文件失败：\(error.localizedDescription)"
    }
  }

  private func fetchRemote() {
    let raw = model.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil, url.user == nil else {
      model.errorMessage = "请输入有效的 http/https 远端规则地址"
      return
    }
    model.busy = true; model.errorMessage = nil; model.notice = nil; model.parsed = []
    Task {
      defer { model.busy = false }
      var request = URLRequest(url: url)
      request.timeoutInterval = 25
      request.setValue("clash.meta", forHTTPHeaderField: "User-Agent")
      request.setValue("text/plain, text/yaml, application/yaml, */*", forHTTPHeaderField: "Accept")
      do {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { model.errorMessage = "远端没有返回有效响应"; return }
        guard (200..<300).contains(http.statusCode) else { model.errorMessage = "下载规则失败：HTTP \(http.statusCode)"; return }
        guard data.count <= 5 * 1024 * 1024 else { model.errorMessage = "远端规则文件过大（超过 5MB）"; return }
        guard let text = String(data: data, encoding: .utf8) else { model.errorMessage = "远端返回内容不是 UTF-8 文本"; return }
        model.fileName = url.lastPathComponent
        parseAndStore(text, label: url.host ?? raw)
      } catch {
        model.errorMessage = "下载远端规则失败：\(error.localizedDescription)"
      }
    }
  }
}
