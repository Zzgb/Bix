import AppKit
import Combine
import SwiftUI

// MARK: - 表单状态

struct ChainHopDraft {
  var mode: String = "node" // node / group / manual
  var profileId: String = ""
  var node: String = ""
  var group: String = ""
  var manualType: String = "socks5" // http / socks5
  var server: String = ""
  var port: String = "1080"
  var username: String = ""
  var password: String = ""
}

@MainActor
private final class ChainEditorModel: ObservableObject {
  @Published var name: String
  @Published var enabled: Bool
  @Published var entry: ChainHopDraft
  @Published var exit: ChainHopDraft
  @Published var errorMessage: String?

  let original: NativeProxyChain
  let isNew: Bool

  init(chain: NativeProxyChain?, catalogs: [NativeChainProfileCatalog], defaultProfileId: String) {
    let home = catalogs.first { $0.id == defaultProfileId }
    let draft = chain ?? NativeProxyChain(id: "chain-\(UUID().uuidString.lowercased())", name: "", firstHop: "", exit: "", enabled: true)
    original = draft
    isNew = chain == nil
    name = draft.name
    enabled = draft.enabled

    var entryDraft = ChainHopDraft()
    if let custom = draft.customFirstHop {
      entryDraft.mode = "manual"
      entryDraft.manualType = custom.type
      entryDraft.server = custom.server
      entryDraft.port = String(custom.port)
      entryDraft.username = custom.username ?? ""
      entryDraft.password = custom.password ?? ""
    } else if !draft.firstHop.isEmpty {
      let pid = draft.firstHopProfileId ?? defaultProfileId
      entryDraft.profileId = pid
      if pid == defaultProfileId, home?.groups.contains(draft.firstHop) == true {
        entryDraft.mode = "group"; entryDraft.group = draft.firstHop
      } else {
        entryDraft.mode = "node"; entryDraft.node = draft.firstHop
      }
    } else {
      entryDraft.profileId = defaultProfileId
      entryDraft.node = (home?.nodes.first ?? home?.chains.first ?? "")
    }
    if entryDraft.profileId.isEmpty { entryDraft.profileId = defaultProfileId }
    if entryDraft.mode == "node", entryDraft.node.isEmpty {
      let catalog = catalogs.first { $0.id == entryDraft.profileId }
      entryDraft.node = catalog?.nodes.first ?? ""
    }
    if entryDraft.mode == "group", entryDraft.group.isEmpty { entryDraft.group = home?.groups.first ?? "" }
    entry = entryDraft

    var exitDraft = ChainHopDraft()
    if let custom = draft.customExit {
      exitDraft.mode = "manual"
      exitDraft.manualType = custom.type
      exitDraft.server = custom.server
      exitDraft.port = String(custom.port)
      exitDraft.username = custom.username ?? ""
      exitDraft.password = custom.password ?? ""
    } else if !draft.exit.isEmpty {
      exitDraft.mode = "node"
      exitDraft.profileId = draft.exitProfileId ?? defaultProfileId
      exitDraft.node = draft.exit
    } else {
      exitDraft.mode = "node"
      exitDraft.profileId = defaultProfileId
      exitDraft.node = home?.nodes.first { $0 != entryDraft.node } ?? home?.nodes.first ?? ""
    }
    exit = exitDraft
  }

  func buildValidation(catalogs: [NativeChainProfileCatalog], ownerProfileId: String, chains: [NativeProxyChain]) -> String? {
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedName.isEmpty else { return "请填写链式节点名称" }
    guard trimmedName.count <= 80, !trimmedName.contains(",") else { return "名称不能包含逗号且不超过 80 个字符" }
    guard !trimmedName.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return "名称不能包含控制字符" }
    guard let home = catalogs.first(where: { $0.id == ownerProfileId }) else { return "当前订阅不存在" }
    let otherChains = chains.filter { $0.id != original.id }
    let enabledChainNames = Set(otherChains.filter(\.enabled).map(\.name))
    if home.nodes.contains(trimmedName) || home.groups.contains(trimmedName) || enabledChainNames.contains(trimmedName) { return "名称「\(trimmedName)」已被节点、策略组或链式节点使用" }
    if otherChains.contains(where: { $0.name == trimmedName }) { return "已有同名链式节点" }

    if entry.mode != "manual" {
      guard let catalog = catalogs.first(where: { $0.id == entry.profileId }) else { return "前置订阅不存在" }
      if entry.mode == "group" {
        guard entry.profileId == ownerProfileId, home.groups.contains(entry.group) else { return "前置策略组只能选择当前订阅中已有的分组" }
      } else {
        if entry.profileId == ownerProfileId {
          if entry.node == trimmedName || entry.node == original.name { return "前置不能引用自身" }
          guard home.nodes.contains(entry.node) || enabledChainNames.contains(entry.node) else { return "前置节点已不可用，请重新选择" }
        } else {
          // 跨订阅前置只能引用真实静态节点，不能引用其他订阅的策略组或链式节点。
          guard catalog.nodes.contains(entry.node) else { return "跨订阅前置只能选择真实订阅节点" }
        }
      }
    }
    if let problem = validateManual(entry, isUsed: entry.mode == "manual", label: "前置") { return problem }

    if exit.mode == "node" {
      guard let catalog = catalogs.first(where: { $0.id == exit.profileId }) else { return "出口订阅不存在" }
      guard catalog.nodes.contains(exit.node) else { return "出口必须选择真实订阅节点（不能是链式节点、策略组或信息节点）" }
      if entry.mode == "node", entry.profileId == exit.profileId, entry.node == exit.node { return "前置与出口不能是同一节点" }
    } else if let problem = validateManual(exit, isUsed: true, label: "出口") { return problem }

    // 保存前做与编译器一致的循环/嵌套深度校验，避免保存后才发现不可用。
    let candidate = buildChain(ownerProfileId: ownerProfileId)
    if candidate.enabled {
      var byName: [String: NativeProxyChain] = [:]
      for chain in otherChains where chain.enabled { byName[chain.name] = chain }
      byName[trimmedName] = candidate
      var visited = Set<String>()
      var current: NativeProxyChain? = byName[trimmedName]
      var depth = 0
      while let c = current {
        if !visited.insert(c.name).inserted { return "链式代理存在循环依赖" }
        depth += 1
        if depth > NativeProxyChainCompiler.maxNestingDepth { return "链式代理嵌套层级过深（最多 \(NativeProxyChainCompiler.maxNestingDepth) 层）" }
        if c.customFirstHop != nil { break }
        guard (c.firstHopProfileId ?? ownerProfileId) == ownerProfileId, let parent = byName[c.firstHop] else { break }
        current = parent
      }
    }
    return nil
  }

  private func validateManual(_ hop: ChainHopDraft, isUsed: Bool, label: String) -> String? {
    guard isUsed else { return nil }
    guard !hop.server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "请填写\(label)代理服务器地址" }
    guard let port = Int(hop.port.trimmingCharacters(in: .whitespaces)), (1...65535).contains(port) else { return "\(label)代理端口需为 1–65535" }
    let hasUser = !hop.username.isEmpty, hasPass = !hop.password.isEmpty
    guard hasUser == hasPass else { return "\(label)代理的用户名和密码需同时填写或同时留空" }
    return nil
  }

  func buildChain(ownerProfileId: String) -> NativeProxyChain {
    func custom(_ hop: ChainHopDraft) -> NativeProxyChainCustomHop? {
      guard hop.mode == "manual" else { return nil }
      let port = Int(hop.port.trimmingCharacters(in: .whitespaces)) ?? 1080
      return NativeProxyChainCustomHop(type: hop.manualType, server: hop.server.trimmingCharacters(in: .whitespacesAndNewlines), port: port,
                                       username: hop.username.isEmpty ? nil : hop.username, password: hop.password.isEmpty ? nil : hop.password)
    }
    var chain = original
    chain.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    chain.enabled = enabled
    if entry.mode == "manual" {
      chain.customFirstHop = custom(entry); chain.firstHop = ""; chain.firstHopProfileId = nil
    } else if entry.mode == "group" {
      chain.customFirstHop = nil; chain.firstHop = entry.group; chain.firstHopProfileId = ownerProfileId
    } else {
      chain.customFirstHop = nil; chain.firstHop = entry.node; chain.firstHopProfileId = entry.profileId == ownerProfileId ? nil : entry.profileId
    }
    if exit.mode == "manual" {
      chain.customExit = custom(exit); chain.exit = ""; chain.exitProfileId = nil
    } else {
      chain.customExit = nil; chain.exit = exit.node; chain.exitProfileId = exit.profileId == ownerProfileId ? nil : exit.profileId
    }
    return chain
  }
}

// MARK: - 管理面板

private final class ProxyChainsViewModel: ObservableObject {
  @Published var editor: ChainEditorModel?
}

struct ProxyChainsManagerView: View {
  @EnvironmentObject private var store: CoreStore
  @StateObject private var model = ProxyChainsViewModel()
  let onClose: () -> Void

  var body: some View {
    Group {
      if let editor = model.editor {
        ChainEditorView(editor: editor, store: store, catalogs: catalogs, ownerProfileId: store.activeProfileId ?? "", onBack: { model.editor = nil })
      } else {
        chainList
      }
    }
    .frame(width: 660, height: 620)
    .background(Color(nsColor: .windowBackgroundColor))
    .onAppear { store.ensureOfflinePreview() }
  }

  private var catalogs: [NativeChainProfileCatalog] {
    NativeProxyChainCompiler.catalog(for: store.profiles, chainsByProfile: store.proxyChainsByProfile)
  }

  private var chainList: some View {
    VStack(spacing: 0) {
      HStack(alignment: .center, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text("链式节点").font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.primary)
          Text("流量先经过前置代理，再由出口节点转发到目标").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.72))
        }
        Spacer()
        Button("新增链式代理") { openNew() }
          .buttonStyle(.borderedProminent)
          .disabled(store.isRunning && store.isChanging)
        Button("关闭") { onClose() }.buttonStyle(.bordered)
      }
      .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
      Divider().opacity(0.5)
      let chains = store.activeProxyChains
      if chains.isEmpty {
        VStack(spacing: 10) {
          Image(systemName: "link.badge.plus").font(.system(size: 28, weight: .light)).foregroundStyle(Color.accentColor)
          Text("暂无链式节点").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
          Text("保存后会像普通节点一样出现在可选策略组中，可用于规则目标或在节点页选中。").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.72)).multilineTextAlignment(.center)
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 10) {
            ForEach(chains) { chain in
              chainRow(chain)
            }
          }
          .padding(16)
        }
      }
    }
  }

  private func chainRow(_ chain: NativeProxyChain) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Toggle("", isOn: Binding(get: { chain.enabled }, set: { store.setProxyChainEnabled(chain.id, enabled: $0) }))
          .labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityLabel("启用链式节点 \(chain.name)")
        VStack(alignment: .leading, spacing: 2) {
          Text(chain.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
          Text(description(chain)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.74)).lineLimit(2).truncationMode(.middle)
        }
        Spacer(minLength: 8)
        Button("编辑") { openEdit(chain) }.buttonStyle(.bordered).controlSize(.small)
        Button("删除") { confirmDelete(chain) }.buttonStyle(.bordered).controlSize(.small)
      }
      if let issue = store.chainCompileIssue(for: chain) {
        Text("不可用：\(issue)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
      }
    }
    .nodexCard(padding: 14)
  }

  private func description(_ chain: NativeProxyChain) -> String {
    func hop(_ custom: NativeProxyChainCustomHop?, profileId: String?, name: String) -> String {
      if let custom { return "\(custom.type.uppercased()) · \(custom.server):\(custom.port)" }
      let profileName = store.profiles.first { $0.id == (profileId ?? store.activeProfileId) }?.name ?? "当前订阅"
      return "\(profileName) · \(name)"
    }
    return "\(hop(chain.customFirstHop, profileId: chain.firstHopProfileId, name: chain.firstHop)) → \(hop(chain.customExit, profileId: chain.exitProfileId, name: chain.exit))"
  }

  private func openNew() {
    store.ensureOfflinePreview()
    model.editor = ChainEditorModel(chain: nil, catalogs: catalogs, defaultProfileId: store.activeProfileId ?? "")
  }

  private func openEdit(_ chain: NativeProxyChain) {
    store.ensureOfflinePreview()
    model.editor = ChainEditorModel(chain: chain, catalogs: catalogs, defaultProfileId: store.activeProfileId ?? "")
  }

  private func confirmDelete(_ chain: NativeProxyChain) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "删除链式节点「\(chain.name)」？"
    alert.informativeText = "只删除本机的链式配置，不会修改订阅原始节点。使用该链式节点的规则或策略组可能需要重新选择。"
    alert.addButton(withTitle: "删除")
    alert.addButton(withTitle: "取消")
    if alert.runModal() == .alertFirstButtonReturn { store.deleteProxyChain(chain.id) }
  }
}

// MARK: - 编辑面板

private struct ChainEditorView: View {
  @ObservedObject var editor: ChainEditorModel
  @ObservedObject var store: CoreStore
  let catalogs: [NativeChainProfileCatalog]
  let ownerProfileId: String
  let onBack: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button(action: onBack) {
          HStack(spacing: 4) { Image(systemName: "chevron.left"); Text("返回") }.font(.system(size: 12.5, weight: .medium)).foregroundStyle(.primary)
        }.buttonStyle(.plain)
        Text(editor.isNew ? "新增链式代理" : "编辑链式代理").font(.system(size: 17, weight: .bold, design: .rounded)).foregroundStyle(.primary)
        Spacer()
      }
      .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 10)
      Divider().opacity(0.5)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          VStack(alignment: .leading, spacing: 10) {
            Text("链式节点名称").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.8))
            TextField("例如 香港落地", text: $editor.name).textFieldStyle(.roundedBorder)
            Toggle("启用此链式节点", isOn: $editor.enabled).toggleStyle(.checkbox).font(.system(size: 12.5)).foregroundStyle(.primary)
          }
          .nodexCard(padding: 14)

          HopEditorCard(title: "前置代理", hint: "可选真实节点、同订阅策略组、已启用的链式节点或手动 HTTP / SOCKS5", hop: $editor.entry, catalogs: catalogs, ownerProfileId: ownerProfileId, allowsGroup: true, allowsChainEntry: true, excludedChainNames: [editor.name.trimmingCharacters(in: .whitespacesAndNewlines), editor.original.name])
          HopEditorCard(title: "出口代理", hint: "必须是真实订阅节点或手动 HTTP / SOCKS5", hop: $editor.exit, catalogs: catalogs, ownerProfileId: ownerProfileId, allowsGroup: false, allowsChainEntry: false, excludedChainNames: [])

          if let error = editor.errorMessage {
            NodexNotice(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange, onDismiss: { editor.errorMessage = nil })
          }
          HStack {
            Spacer()
            Button("取消") { onBack() }.buttonStyle(.bordered)
            Button(editor.isNew ? "保存链式节点" : "保存修改") { save() }.buttonStyle(.borderedProminent)
          }
        }
        .padding(18)
      }
    }
  }

  private func save() {
    if let error = editor.buildValidation(catalogs: catalogs, ownerProfileId: ownerProfileId, chains: store.activeProxyChains) {
      editor.errorMessage = error
      return
    }
    let chain = editor.buildChain(ownerProfileId: ownerProfileId)
    editor.errorMessage = nil
    if editor.isNew { store.addProxyChain(chain) } else { store.updateProxyChain(chain) }
    onBack()
  }
}

private struct HopEditorCard: View {
  let title: String
  let hint: String
  @Binding var hop: ChainHopDraft
  let catalogs: [NativeChainProfileCatalog]
  let ownerProfileId: String
  let allowsGroup: Bool
  let allowsChainEntry: Bool
  let excludedChainNames: Set<String>

  private var catalog: NativeChainProfileCatalog? { catalogs.first { $0.id == hop.profileId } ?? catalogs.first { $0.id == ownerProfileId } }
  private var nodeOptions: [String] {
    guard let catalog else { return [] }
    var options = catalog.nodes
    // 仅前置允许引用同订阅已启用的链式节点；出口始终只列真实静态节点。
    if allowsChainEntry, hop.profileId == ownerProfileId {
      for chain in catalog.chains where !excludedChainNames.contains(chain) && !options.contains(chain) { options.append(chain) }
    }
    return options
  }
  private var profileChoices: [NativeChainProfileCatalog] {
    allowsGroup && hop.mode == "group" ? catalogs.filter { $0.id == ownerProfileId } : catalogs
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      Text(title).font(.system(size: 13.5, weight: .bold, design: .rounded)).foregroundStyle(.primary)
      Text(hint).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72))
      Picker(title + "方式", selection: $hop.mode) {
        Text("订阅节点").tag("node")
        if allowsGroup { Text("订阅策略组").tag("group") }
        Text("手动 HTTP / SOCKS5").tag("manual")
      }
      .pickerStyle(.segmented).labelsHidden().frame(width: allowsGroup ? 360 : 260)
      .onChange(of: hop.mode) { _, _ in normalizeSelection() }
      if hop.mode == "manual" {
        manualFields
      } else {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 10) {
            Text("订阅").font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.78)).frame(width: 44, alignment: .leading)
            Picker("订阅", selection: $hop.profileId) {
              ForEach(profileChoices) { item in Text(item.name).tag(item.id) }
            }.labelsHidden().pickerStyle(.menu).frame(maxWidth: 260, alignment: .leading)
            .onChange(of: hop.profileId) { _, _ in normalizeSelection() }
          }
          HStack(spacing: 10) {
            Text(hop.mode == "group" ? "策略组" : "节点").font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.78)).frame(width: 44, alignment: .leading)
            if hop.mode == "group" {
              Picker("策略组", selection: $hop.group) {
                ForEach(catalogs.first { $0.id == ownerProfileId }?.groups ?? [], id: \.self) { name in Text(name).tag(name) }
              }.labelsHidden().pickerStyle(.menu).frame(maxWidth: 300, alignment: .leading)
            } else {
              Picker("节点", selection: $hop.node) {
                ForEach(nodeOptions, id: \.self) { name in
                  Text(catalog?.chains.contains(name) == true ? "\(name) · 链式节点" : name).tag(name)
                }
              }.labelsHidden().pickerStyle(.menu).frame(maxWidth: 330, alignment: .leading)
            }
          }
        }
      }
    }
    .nodexCard(padding: 14)
    .onAppear { normalizeSelection() }
  }

  @ViewBuilder private var manualFields: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 10) {
        Picker("协议", selection: $hop.manualType) {
          Text("SOCKS5").tag("socks5")
          Text("HTTP").tag("http")
        }.labelsHidden().pickerStyle(.segmented).frame(width: 150)
        TextField("服务器地址（域名或 IP）", text: $hop.server).textFieldStyle(.roundedBorder)
        TextField("端口", text: $hop.port).textFieldStyle(.roundedBorder).frame(width: 76)
      }
      HStack(spacing: 10) {
        TextField("用户名（可选）", text: $hop.username).textFieldStyle(.roundedBorder)
        SecureField("密码（可选）", text: $hop.password).textFieldStyle(.roundedBorder)
      }
      Text("用户名与密码需同时填写或同时留空。").font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.7))
    }
  }

  private func normalizeSelection() {
    if hop.profileId.isEmpty { hop.profileId = ownerProfileId }
    if hop.mode == "group" {
      let groups = catalogs.first { $0.id == ownerProfileId }?.groups ?? []
      if !groups.contains(hop.group) { hop.group = groups.first ?? "" }
    } else if hop.mode == "node" {
      if !profileChoices.contains(where: { $0.id == hop.profileId }) { hop.profileId = profileChoices.first?.id ?? ownerProfileId }
      if !nodeOptions.contains(hop.node) { hop.node = nodeOptions.first ?? "" }
    }
  }
}
