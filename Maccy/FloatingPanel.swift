import ApplicationServices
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

/// The application and focused text element that were active immediately
/// before Maccy was summoned. Double-click paste restores this target instead
/// of relying on whatever happens to be frontmost after the panel closes.
@MainActor
struct PasteTarget {
  static var current: PasteTarget?

  let application: NSRunningApplication
  let focusedElement: AXUIElement?

  static func capture() {
    guard let app = NSWorkspace.shared.frontmostApplication,
          app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
    let element = AXUIElementCreateApplication(app.processIdentifier).focusedElement
    current = PasteTarget(application: app, focusedElement: element)
  }

  /// Returns true once the original app is frontmost again and its focused
  /// element has been re-asserted. No arbitrary delay is added.
  @discardableResult
  func restore() -> Bool {
    application.activate(options: [])

    if let focusedElement {
      var settable = DarwinBoolean(false)
      let check = AXUIElementIsAttributeSettable(
        focusedElement,
        kAXFocusedAttribute as CFString,
        &settable
      )
      if check == .success && settable.boolValue {
        AXUIElementSetAttributeValue(focusedElement, kAXFocusedAttribute as CFString, focusedElement)
      } else {
        AXUIElementPerformAction(focusedElement, kAXRaiseAction as CFString)
      }
    }

    // Only wait as long as it takes the target app to actually become frontmost.
    var ready = false
    for _ in 0..<30 {
      if NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier {
        ready = true
        break
      }
      usleep(10_000)
    }
    guard ready else { return false }

    if let focusedElement,
       let nowFocused = AXUIElementCreateApplication(application.processIdentifier).focusedElement,
       !CFEqual(nowFocused, focusedElement) {
      AXUIElementSetAttributeValue(focusedElement, kAXFocusedAttribute as CFString, focusedElement)
    }
    return true
  }
}

private extension AXUIElement {
  var focusedElement: AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(self, kAXFocusedAttribute as CFString, &value) == .success,
          let value else { return nil }
    guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    // swiftlint:disable:next force_cast
    return (value as! AXUIElement)
  }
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
    // Snapshot the app and focused input element before the panel takes key
    // focus. This must happen once per presentation, before any hover or click.
    PasteTarget.capture()

    // The list is now a single column; the preview lives in its own floating
    // panel, so the main window no longer reserves a fixed left column.
    let contentWidth = max(
      AppState.shared.preview.minimumContentWidth,
      Defaults[.windowSize].width
    )
    let finalWidth = contentWidth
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

    // Show the cursor-following preview alongside the list.
    AppState.shared.preview.state = .open
    AppState.shared.floatingPreview.present()
    AppState.shared.ensurePreviewSelection()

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
    let anchorX = frame.minX + frame.width / 2 - screenFrame.minX
    let anchorY = frame.maxY - screenFrame.minY
    Defaults[.windowPosition] = NSPoint(
      x: anchorX / screenFrame.width,
      y: anchorY / screenFrame.height
    )
  }

  func saveWindowFrame(frame: NSRect) {
    let contentWidth = max(
      AppState.shared.preview.minimumContentWidth,
      frame.size.width
    )
    Defaults[.windowSize] = NSSize(width: contentWidth, height: frame.size.height)
    saveWindowPosition()
  }

  func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
    var finalFrameSize = frameSize
    finalFrameSize.width = max(
      finalFrameSize.width,
      AppState.shared.preview.minimumContentWidth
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
    // Don't hide while a modal interaction or the floating preview is active.
    let previewIsKey = NSApp.keyWindow is FloatingPreviewPanel
    if NSApp.alertWindow == nil && !previewIsKey && !AppState.shared.suppressPopupAutoClose {
      close()
    }
  }

  override func close() {
    super.close()
    let appState = AppState.shared
    appState.floatingPreview.dismiss()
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
