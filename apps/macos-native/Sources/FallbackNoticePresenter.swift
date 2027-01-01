import AppKit
import SwiftUI

/// 系统通知权限被拒绝/撤销或提交失败时的兜底提示：仅在系统通知无法送达时显示右上角浮层。
/// 正常情况下所有操作结果统一走规则命中同款的 UNUserNotificationCenter 系统通知。
@MainActor
final class FallbackNoticePresenter {
  static let shared = FallbackNoticePresenter()

  private var panel: NSPanel?
  private var hosting: NSView?
  private var dismissWork: DispatchWorkItem?

  private init() {}

  func show(text: String, isError: Bool) {
    dismissWork?.cancel()
    let width: CGFloat = 360
    let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    let textWidth = width - 14 - 14 - 16 - 10 - 20
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.lineSpacing = 2
    let measured = (text as NSString).boundingRect(
      with: NSSize(width: max(80, textWidth), height: 400),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font, .paragraphStyle: paragraph]
    ).height
    let height = min(240, max(56, ceil(measured) + 28))
    let view = FallbackNoticeView(text: text, isError: isError) { [weak self] in self?.dismiss() }
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let window: NSPanel
    if let existing = panel {
      window = existing
    } else {
      let created = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: width, height: height),
        styleMask: [.nonactivatingPanel, .borderless],
        backing: .buffered,
        defer: false
      )
      created.isOpaque = false
      created.backgroundColor = .clear
      created.hasShadow = true
      created.level = .statusBar
      created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
      created.hidesOnDeactivate = false
      created.isMovable = false
      panel = created
      window = created
    }
    window.contentView = host
    hosting = host
    let screen = NSScreen.main ?? NSScreen.screens.first
    let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let origin = NSPoint(x: visible.maxX - width - 16, y: visible.maxY - height - 12)
    window.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
    window.orderFrontRegardless()
    let work = DispatchWorkItem { [weak self] in self?.dismiss() }
    dismissWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 8.0 : 4.0), execute: work)
  }

  func dismiss() {
    dismissWork?.cancel()
    dismissWork = nil
    panel?.orderOut(nil)
    panel?.contentView = nil
    hosting = nil
  }
}

private struct FallbackNoticeView: View {
  let text: String
  let isError: Bool
  let onClose: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(isError ? Color.orange : Color.green)
        .padding(.top, 1)
      Text(text)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.primary)
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Button(action: onClose) {
        Image(systemName: "xmark")
          .font(.system(size: 10, weight: .bold))
          .foregroundStyle(.primary.opacity(0.72))
          .frame(width: 20, height: 20)
          .background(Color.primary.opacity(0.08), in: Circle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("关闭提示")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
  }
}
