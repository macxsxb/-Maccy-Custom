import Defaults
import SwiftUI

/// Maccy is an accessory app with a nonactivating panel. AppKit may treat the
/// first click after a hotkey invocation as an activation click unless the root
/// view explicitly accepts it. Without this, the first click on the fixed
/// preview toolbar can be swallowed until the list is clicked once.
private final class PanelHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    return true
  }

  // Avoid an optimizer crash in Release builds for synthesized NSView deinit.
  deinit {}
}

// An NSPanel subclass that implements floating panel traits.
// https://stackoverflow.com/questions/46023769/how-to-show-a-window-without-stealing-focus-on-macos
class FloatingPanel<Content: View>: NSPanel, NSWindowDelegate {
  var isPresented: Bool = false
  var statusBarButton: NSStatusBarButton?
  let onClose: () -> Void

  override var isMovable: Bool {
    get { Defaults[.popupPosition] != .statusItem }
    set {}
  }

  init(
    contentRect: NSRect,
    identifier: String = "",
    statusBarButton: NSStatusBarButton? = nil,
    onClose: @escaping () -> Void,
    view: () -> Content
  ) {
    self.onClose = onClose

    super.init(
        contentRect: contentRect,
        styleMask: [.nonactivatingPanel, .resizable, .closable, .fullSizeContentView],
        backing: .buffered,
        defer: false
    )

    self.statusBarButton = statusBarButton
    self.identifier = NSUserInterfaceItemIdentifier(identifier)

    Defaults[.windowSize] = contentRect.size
    delegate = self

    animationBehavior = .none
    isFloatingPanel = true
    level = .statusBar
    collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = true
    hidesOnDeactivate = false
    backgroundColor = .clear
    titlebarSeparatorStyle = .none

    // Hide all traffic light buttons
    standardWindowButton(.closeButton)?.isHidden = true
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true

    contentView = PanelHostingView(
      rootView: FloatingPanelRootView(content: view())
    )
    applyRoundedCorners()
  }

  // Explicit (empty) deinit works around a Swift 6.3 -O EarlyPerfInliner crash
  // on the compiler-synthesized deinit of this NSPanel subclass.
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

  func toggle(height: CGFloat, at popupPosition: PopupPosition = Defaults[.popupPosition]) {
    if isPresented {
      close()
    } else {
      open(height: height, at: popupPosition)
    }
  }

  func open(height: CGFloat, at popupPosition: PopupPosition = Defaults[.popupPosition]) {
    let contentWidth = max(
      AppState.shared.preview.minimumContentWidth,
      Defaults[.windowSize].width
    )
    let finalWidth = contentWidth + Popup.previewWidth + Popup.dividerWidth
    let finalHeight = AppState.shared.popup.heightForOpening()
    let finalSize = NSSize(width: finalWidth, height: finalHeight)

    setContentSize(finalSize)

    // Read the cursor once per presentation. Everything below uses this
    // snapshot, so hovering, selecting or resizing content cannot move the
    // window after it has been shown.
    let mouseLocation = NSEvent.mouseLocation
    let requestedOrigin = popupPosition.origin(
      size: frame.size,
      statusBarButton: statusBarButton,
      mouseLocation: mouseLocation,
      listColumnLeading: Popup.listColumnLeading
    )
    setFrameOrigin(
      constrainedToVisibleScreen(requestedOrigin, size: frame.size, mouseLocation: mouseLocation)
    )
    orderFrontRegardless()
    makeKey()
    isPresented = true

    if popupPosition == .statusItem {
      DispatchQueue.main.async {
        self.statusBarButton?.isHighlighted = true
      }
    }
  }

  /// The fixed layout is resolved before the panel is shown. Later content
  /// changes must not move or recenter the window, so there is no resize path.
  func verticallyResize(to newHeight: CGFloat) {}

  private func constrainedToVisibleScreen(
    _ origin: NSPoint,
    size: NSSize,
    mouseLocation: NSPoint
  ) -> NSPoint {
    let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) }
      ?? NSScreen.forPopup
      ?? NSScreen.main
    guard let visibleFrame = screen?.visibleFrame else { return origin }

    let maxX = max(visibleFrame.minX, visibleFrame.maxX - size.width)
    let maxY = max(visibleFrame.minY, visibleFrame.maxY - size.height)
    return NSPoint(
      x: min(max(origin.x, visibleFrame.minX), maxX),
      y: min(max(origin.y, visibleFrame.minY), maxY)
    )
  }

  func saveWindowPosition() {
    guard let screenFrame = screen?.visibleFrame else { return }
    let contentWidth = max(
      0,
      frame.width - Popup.previewWidth - Popup.dividerWidth
    )

    let anchorX = frame.minX + contentWidth / 2 - screenFrame.minX
    let anchorY = frame.maxY - screenFrame.minY
    Defaults[.windowPosition] = NSPoint(
      x: anchorX / screenFrame.width,
      y: anchorY / screenFrame.height
    )
  }

  func saveWindowFrame(frame: NSRect) {
    let contentWidth = max(
      AppState.shared.preview.minimumContentWidth,
      frame.size.width - Popup.previewWidth - Popup.dividerWidth
    )
    Defaults[.windowSize] = NSSize(width: contentWidth, height: frame.size.height)
    saveWindowPosition()
  }

  func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
    var finalFrameSize = frameSize
    finalFrameSize.width = max(
      finalFrameSize.width,
      Popup.previewWidth + Popup.dividerWidth + AppState.shared.preview.minimumContentWidth
    )
    finalFrameSize.height = max(finalFrameSize.height, AppState.shared.popup.minimumHeight)

    saveWindowFrame(
      frame: NSRect(origin: frame.origin, size: finalFrameSize)
    )
    return finalFrameSize
  }

  func windowDidMove(_ notification: Notification) {
    guard isPresented else { return }
    saveWindowPosition()
  }

  override func resignKey() {
    super.resignKey()
    // Don't hide while a modal interaction from this panel is active.
    if NSApp.alertWindow == nil && !AppState.shared.suppressPopupAutoClose {
      close()
    }
  }

  override func close() {
    super.close()
    let appState = AppState.shared
    appState.preview.state = .closed
    appState.isEditingItem = false
    appState.navigator.isDragAndDropInProgress = false
    appState.navigator.isManualMultiSelect = false
    appState.resetExcludedHoverCount()
    isMovableByWindowBackground = true
    isPresented = false
    statusBarButton?.isHighlighted = false
    onClose()
  }

  // Allow text inputs inside the panel to receive focus
  override var canBecomeKey: Bool {
    return true
  }
}

private struct FloatingPanelRootView<Content: View>: View {
  let content: Content

  var body: some View {
    content
      .ignoresSafeArea()
  }
}
