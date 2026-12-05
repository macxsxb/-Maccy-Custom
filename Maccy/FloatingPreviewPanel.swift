import AppKit
import SwiftUI

/// Host view that accepts the first click so the floating preview's toolbar
/// buttons respond immediately (the panel is nonactivating).
final class PreviewHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    return true
  }
  deinit {}
}

/// A borderless, nonactivating panel that floats above the history list. It
/// hosts the same preview content the fixed left column used to show: toolbar
/// (pin/edit/delete), the scrollable body, and the pinned metadata footer.
final class FloatingPreviewPanel: NSPanel {
  // Becoming key is required for the edit sheet to work; the nonactivating
  // style mask keeps the app from stealing focus from the previous target.
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  init(contentView hostView: NSView) {
    super.init(
      contentRect: NSRect(
        origin: .zero,
        size: NSSize(
          width: Popup.floatingPreviewMinWidth,
          height: Popup.floatingPreviewMinHeight
        )
      ),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )

    isFloatingPanel = true
    level = NSWindow.Level(rawValue: Int(NSWindow.Level.statusBar.rawValue) + 1)
    collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    animationBehavior = .none
    hidesOnDeactivate = false
    ignoresMouseEvents = false
    self.contentView = hostView
    applyRoundedCorners()
  }

  deinit {}

  private func applyRoundedCorners() {
    let radius = Popup.cornerRadius + Popup.horizontalPadding
    for view in [contentView, contentView?.superview].compactMap({ $0 }) {
      view.wantsLayer = true
      view.layer?.cornerRadius = radius
      view.layer?.cornerCurve = .continuous
      view.layer?.masksToBounds = true
    }
  }

  func present() {
    orderFrontRegardless()
  }

  override func close() {
    super.close()
    orderOut(nil)
  }
}
