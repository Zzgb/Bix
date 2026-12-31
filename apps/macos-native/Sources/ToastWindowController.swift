import AppKit
import SwiftUI

/// 全局轻量提示窗：独立悬浮 NSPanel，不占用主页面的布局空间，也不抢键盘焦点。
@MainActor
final class ToastWindowController {
  static let shared = ToastWindowController()
  private var panel: NSPanel?
  private var hideTask: DispatchWorkItem?

  private init() {}

  func show(_ message: String, sticky: Bool) {
    hideTask?.cancel()
    let screen = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    let maxWidth = min(480, screen.width - 40)
    let estimated = CGFloat(message.count) * 13.5 + 64
    let width = min(max(estimated, 200), maxWidth)
    let usableTextWidth = max(120, width - 62)
    let lineCount = max(1, Int(ceil(Double(message.count) * 13.5 / Double(usableTextWidth))))
    let height = min(140, CGFloat(min(lineCount, 6)) * 18 + 30)
    let host = NSHostingView(rootView: ToastHUDView(message: message, sticky: sticky))
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let panel = self.panel ?? makePanel()
    panel.contentView = host
    self.panel = panel
    panel.setFrame(NSRect(x: screen.maxX - width - 20, y: screen.maxY - height - 18, width: width, height: height), display: true)
    panel.orderFrontRegardless()
    let delay: TimeInterval = sticky ? 6.0 : 2.6
    let item = DispatchWorkItem { [weak self] in
      Task { @MainActor in self?.panel?.orderOut(nil) }
    }
    hideTask = item
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.ignoresMouseEvents = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    return panel
  }
}

private struct ToastHUDView: View {
  let message: String
  let sticky: Bool

  var body: some View {
    HStack(alignment: .top, spacing: 9) {
      Image(systemName: sticky ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(sticky ? Color.orange : Color.green)
        .padding(.top, 1)
      Text(message)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.primary)
        .lineLimit(6)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .windowBackgroundColor).opacity(0.97)))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
  }
}
