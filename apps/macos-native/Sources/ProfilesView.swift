import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 订阅页：展示已导入的订阅/本地配置，支持切换当前配置并查看机场用量。
/// 导入、编辑、刷新与删除等原版完整操作入口会随原生编辑器逐项补齐。
@MainActor
private final class ProfilesViewModel: ObservableObject {
  @Published var showingImport = false
  @Published var sourceFilter: ProfileSource? = nil
  @Published var editingProfile: NativeStoredProfile?
}

/// 订阅来源：与共享存储的 kind 值一一对应，界面统一用这三个中文名称。
enum ProfileSource: String, CaseIterable, Identifiable {
  case flybit = "fboard"
  case link = "subscription"
  case localFile = "file"

  var id: String { rawValue }

  init(kind: String?) {
    switch (kind ?? "subscription").lowercased() {
    case "fboard": self = .flybit
    case "file": self = .localFile
    default: self = .link
    }
  }

  var title: String {
    switch self {
    case .flybit: return "Flybit 账号"
    case .link: return "订阅链接"
    case .localFile: return "本地文件"
    }
  }

  var symbol: String {
    switch self {
    case .flybit: return "person.crop.circle.fill"
    case .link: return "link"
    case .localFile: return "doc.fill"
    }
  }

  var tint: Color {
    switch self {
    case .flybit: return .accentColor
    case .link: return .teal
    case .localFile: return .orange
    }
  }
}

/// 订阅页：主界面只保留当前订阅摘要与订阅列表，新增订阅统一收进「添加订阅」弹窗。
struct ProfilesView: View {
  @EnvironmentObject private var store: CoreStore
  @EnvironmentObject private var navigation: AppNavigation
  @StateObject private var model = ProfilesViewModel()

  var body: some View {
    PageScaffold(title: "订阅") {
      notices
      if store.profiles.isEmpty {
        emptyCard
      } else {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            NodexSectionTitle(model.sourceFilter == nil ? "全部订阅（\(store.profiles.count)）" : "\(model.sourceFilter?.title ?? "")（\(filteredProfiles.count)）")
            Spacer()
            Button("添加订阅") { model.showingImport = true }.buttonStyle(.borderedProminent).controlSize(.small)
          }
          sourceFilterBar
          if filteredProfiles.isEmpty {
            NodexNotice(symbol: "tray", text: "当前来源下没有订阅。", tint: .secondary)
          }
          ForEach(filteredProfiles) { profile in
            ProfileRow(profile: profile, isActive: profile.id == store.activeProfileId,
                       isRunning: store.isRunning, busy: store.busy || store.isChanging,
                       refreshing: store.refreshingProfileId == profile.id || store.autoUpdatingProfileIds.contains(profile.id),
                       switchAction: { store.activateProfile(profile.id) },
                       refreshAction: { store.refreshProfile(profile.id) },
                       editAction: { model.editingProfile = profile },
                       copyLinkAction: { copyLink(profile) },
                       deleteAction: { confirmDelete(profile) })
          }
        }
      }
    }
    .sheet(isPresented: $model.showingImport) {
      SubscriptionImportSheet(onClose: { model.showingImport = false })
        .environmentObject(store)
    }
    .sheet(item: $model.editingProfile) { profile in
      ProfileEditorSheet(profile: profile, onClose: { model.editingProfile = nil })
        .environmentObject(store)
    }
  }

  private func copyLink(_ profile: NativeStoredProfile) {
    guard let url = profile.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
      store.flash("这条订阅没有可复制的链接")
      return
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url, forType: .string)
    store.flash("已复制订阅链接：\(profile.name)")
  }

  private var filteredProfiles: [NativeStoredProfile] {
    guard let filter = model.sourceFilter else { return store.profiles }
    return store.profiles.filter { ProfileSource(kind: $0.kind) == filter }
  }

  private var sourceFilterBar: some View {
    HStack(spacing: 6) {
      SourceFilterChip(title: "全部", count: store.profiles.count, selected: model.sourceFilter == nil) { model.sourceFilter = nil }
      ForEach(ProfileSource.allCases) { source in
        let count = store.profiles.filter { ProfileSource(kind: $0.kind) == source }.count
        if count > 0 {
          SourceFilterChip(title: source.title, count: count, selected: model.sourceFilter == source) { model.sourceFilter = source }
        }
      }
      Spacer()
    }
  }

  @ViewBuilder private var notices: some View {
    if let problem = store.problem ?? store.observationProblem {
      NodexNotice(symbol: "exclamationmark.triangle.fill", text: problem, tint: .orange)
    }
  }

  private var emptyCard: some View {
    HStack(spacing: 12) {
      Image(systemName: "tray").font(.system(size: 22)).foregroundStyle(Color.accentColor)
      VStack(alignment: .leading, spacing: 3) {
        Text("尚未读取到订阅或配置").font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
        Text("可通过订阅链接、Flybit 账号或本地 YAML 文件添加订阅。").font(.system(size: 12)).foregroundStyle(.primary.opacity(0.78))
      }
      Spacer()
      Button("添加订阅") { model.showingImport = true }.buttonStyle(.borderedProminent)
    }
    .nodexCard()
  }

  private func confirmDelete(_ profile: NativeStoredProfile) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "删除配置「\(profile.name)」？"
    alert.informativeText = "仅移除本机保存的这份配置；如果它正在使用会先断开连接。机场账号中的订阅不受影响，可重新登录或导入。"
    alert.addButton(withTitle: "删除")
    alert.addButton(withTitle: "取消")
    if alert.runModal() == .alertFirstButtonReturn {
      store.deleteProfile(profile.id)
    }
  }

}

/// 订阅卡片上的状态胶囊：文字直接说明状态，颜色只做辅助，不靠颜色单独表意。
private struct ProfileStatusPill: View {
  let text: String
  let tint: Color

  var body: some View {
    Text(text)
      .font(.system(size: 10.5, weight: .semibold))
      .foregroundStyle(tint)
      .padding(.horizontal, 7).padding(.vertical, 2)
      .background(tint.opacity(0.13), in: Capsule())
  }
}

/// 链接订阅的同步状态：正在同步 / 最近一次同步成功 / 最近一次同步失败 / 没有在线同步记录。
private enum ProfileSyncStatus {
  case syncing
  case ok
  case failed(String)
  case never

  var text: String {
    switch self {
    case .syncing: return "同步中…"
    case .ok: return "同步正常"
    case .failed: return "同步失败"
    case .never: return "未同步"
    }
  }

  var tint: Color {
    switch self {
    case .syncing: return .accentColor
    case .ok: return .green
    case .failed: return .orange
    case .never: return .secondary
    }
  }
}

private struct SourceFilterChip: View {
  let title: String
  let count: Int
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Text(title).font(.system(size: 11.5, weight: selected ? .semibold : .medium))
        Text("\(count)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit().opacity(0.78)
      }
      .foregroundStyle(selected ? Color.white : Color.primary)
      .padding(.horizontal, 11).padding(.vertical, 5)
      .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.06)))
      .overlay(Capsule().strokeBorder(Color.primary.opacity(selected ? 0 : 0.10), lineWidth: 1))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct ProfileRow: View {
  @EnvironmentObject private var store: CoreStore
  let profile: NativeStoredProfile
  let isActive: Bool
  let isRunning: Bool
  let busy: Bool
  let refreshing: Bool
  let switchAction: () -> Void
  let refreshAction: () -> Void
  let editAction: () -> Void
  let copyLinkAction: () -> Void
  let deleteAction: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      ZStack {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(isActive ? Color.accentColor.opacity(0.16) : NodexTheme.subtleFill)
          .frame(width: 38, height: 38)
        Image(systemName: source.symbol)
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(isActive ? Color.accentColor : source.tint)
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          Text(profile.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
          ProfileStatusPill(text: source.title, tint: source.tint)
          secondStatus
        }
        if let detail = nodexUsageDetail(profile) {
          Text(detail).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(0.8)).monospacedDigit()
        }
        Text(sourceDetail).font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72)).lineLimit(1).truncationMode(.tail)
        if let updated = nodexDateTime(profile.updatedAt) {
          Text("更新于 \(updated)").font(.system(size: 11, weight: .medium)).foregroundStyle(.primary.opacity(0.68)).monospacedDigit()
        }
      }
      Spacer(minLength: 10)
      VStack(alignment: .trailing, spacing: 6) {
        if isActive {
          ProfileStatusPill(text: "已选中", tint: .accentColor)
        } else {
          Button(isRunning ? "切换并连接" : "设为当前") { switchAction() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(busy)
        }
        HStack(spacing: 6) {
          if profile.url?.isEmpty == false {
            Button(refreshing ? "刷新中…" : "刷新") { refreshAction() }
              .buttonStyle(.bordered)
              .controlSize(.small)
              .disabled(busy || refreshing)
          }
          if source == .flybit {
            Button("复制链接") { copyLinkAction() }
              .buttonStyle(.bordered)
              .controlSize(.small)
              .disabled((profile.url ?? "").isEmpty)
          } else {
            Button("编辑") { editAction() }
              .buttonStyle(.bordered)
              .controlSize(.small)
              .disabled(busy || refreshing)
          }
          Button("删除") { deleteAction() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(busy || refreshing)
        }
      }
    }
    .nodexCard(padding: 16)
    .overlay(
      RoundedRectangle(cornerRadius: NodexTheme.cardRadius, style: .continuous)
        .strokeBorder(isActive ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1.5)
    )
  }

  private var source: ProfileSource { ProfileSource(kind: profile.kind) }

  /// 第二个状态，含义与右侧「已选中」不同：账号类显示账号登录状态，链接订阅显示订阅同步状态；
  /// 本地文件不参与在线同步，不显示。
  @ViewBuilder private var secondStatus: some View {
    switch source {
    case .flybit:
      ProfileStatusPill(text: store.hasFlybitSession ? "账号已登录" : "账号未登录",
                        tint: store.hasFlybitSession ? .green : .orange)
    case .link:
      ProfileStatusPill(text: syncStatus.text, tint: syncStatus.tint)
    case .localFile:
      EmptyView()
    }
  }

  private var syncStatus: ProfileSyncStatus {
    if refreshing { return .syncing }
    if let failure = store.profileSyncFailures[profile.id] { return .failed(failure.message) }
    return (profile.updatedAt ?? "").isEmpty ? .never : .ok
  }

  private var sourceDetail: String {
    switch source {
    case .flybit:
      if let host = profile.url.flatMap({ URL(string: $0)?.host }), !host.isEmpty { return "账号自动获取 · \(host)" }
      return "账号自动获取，刷新时读取账户最新链接"
    case .link:
      var detail = "手动链接导入"
      if let host = profile.url.flatMap({ URL(string: $0)?.host }), !host.isEmpty { detail = "手动链接导入 · \(host)" }
      if case .failed(let reason) = syncStatus { detail += " · 同步失败：\(reason)" }
      return detail
    case .localFile:
      return "本地 YAML 配置，不参与在线刷新与定时更新"
    }
  }
}

/// 订阅用量与到期信息只展示机场实际返回的字段。
func nodexUsageDetail(_ profile: NativeStoredProfile) -> String? {
  var parts: [String] = []
  if let upload = profile.upload, let download = profile.download, upload >= 0, download >= 0 {
    parts.append("已用 \(nodexBytes(upload + download))")
  }
  if let total = profile.total, total > 0 {
    parts.append("总量 \(nodexBytes(total))")
  }
  if let expiry = nodexExpiry(profile.expire) {
    parts.append("到期 \(expiry)")
  }
  return parts.isEmpty ? nil : parts.joined(separator: " · ")
}


/// 「添加订阅」弹窗：链接、Flybit 账号登录、本地文件三种方式集中在这里，导入成功后自动关闭。
struct SubscriptionImportSheet: View {
  @EnvironmentObject private var store: CoreStore
  let onClose: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("添加订阅").font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.primary)
        Spacer()
        Button("关闭") { onClose() }.buttonStyle(.bordered).controlSize(.small)
      }
      .padding(.horizontal, 22)
      .padding(.top, 20)
      .padding(.bottom, 10)
      ScrollView {
        SubscriptionImportCard(onImported: { _ in onClose() })
          .padding(.horizontal, 22)
          .padding(.bottom, 22)
      }
    }
    .frame(width: 580, height: 400)
    .background(Color(nsColor: .windowBackgroundColor))
  }
}


// MARK: - 编辑订阅（链接来源可改链接；本地文件仅改名称；Flybit 账号不提供编辑）

@MainActor
private final class ProfileEditorModel: ObservableObject {
  @Published var name: String
  @Published var url: String
  @Published var busy = false
  @Published var errorMessage: String?

  init(profile: NativeStoredProfile) {
    name = profile.name
    url = profile.url ?? ""
  }
}

private struct ProfileEditorSheet: View {
  @EnvironmentObject private var store: CoreStore
  let profile: NativeStoredProfile
  let onClose: () -> Void
  @StateObject private var model: ProfileEditorModel
  private let source: ProfileSource

  init(profile: NativeStoredProfile, onClose: @escaping () -> Void) {
    self.profile = profile
    self.onClose = onClose
    source = ProfileSource(kind: profile.kind)
    _model = StateObject(wrappedValue: ProfileEditorModel(profile: profile))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("编辑订阅").font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(.primary)
        Text(source.title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(source.tint)
          .padding(.horizontal, 8).padding(.vertical, 3).background(source.tint.opacity(0.13), in: Capsule())
        Spacer()
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("订阅名称").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
        TextField("订阅名称", text: $model.name).textFieldStyle(.roundedBorder).disabled(model.busy)
      }
      if source == .link {
        VStack(alignment: .leading, spacing: 8) {
          Text("订阅链接").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.78))
          TextField("https://…", text: $model.url).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced)).disabled(model.busy)
          Text("保存后从新链接重新下载，校验成功才替换。")
            .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
        }
      } else {
        Text("本地文件只能改名称，换内容请重新导入。")
          .font(.system(size: 11.5)).foregroundStyle(.primary.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
      }
      if let error = model.errorMessage {
        NodexNotice(symbol: "exclamationmark.triangle.fill", text: error, tint: .orange, onDismiss: { model.errorMessage = nil })
      }
      HStack {
        Spacer()
        Button("取消") { onClose() }.buttonStyle(.bordered).disabled(model.busy)
        Button(model.busy ? "保存中…" : "保存") { save() }
          .buttonStyle(.borderedProminent)
          .disabled(model.busy || model.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (source == .link && model.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
      }
    }
    .padding(22)
    .frame(width: 560)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private func save() {
    guard !model.busy else { return }
    model.busy = true
    model.errorMessage = nil
    let targetURL = source == .link ? model.url : ""
    Task {
      defer { model.busy = false }
      do {
        _ = try await store.editSubscriptionProfile(id: profile.id, name: model.name, newURL: targetURL)
        onClose()
      } catch {
        if let importError = error as? SubscriptionImportError { model.errorMessage = importError.message }
        else if let native = error as? NodexNativeError { model.errorMessage = native.message }
        else { model.errorMessage = error.localizedDescription }
      }
    }
  }
}
