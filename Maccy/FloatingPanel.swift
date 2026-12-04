import Defaults
import SwiftUI

// Fade-in stays linear so the panel appears immediately and evenly. Fade-out
// is short and eases out: the panel closes promptly without a visible tail.
private let popupFadeInDuration: TimeInterval = 0.2
private let popupFadeOutDuration: TimeInterval = 0.18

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

  private var fadeToken: UInt = 0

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
    // TODO: Automatically detect Chrome autofill that uses window layer 999 and set to screenSaver (1000). See #1403.
    level = .statusBar
    collectionBehavior = [.auxiliary, .stationary, .moveToActiveSpace, .fullScreenAuxiliary]
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isMovableByWindowBackground = true
    hidesOnDeactivate = false
    backgroundColor = .clear
    titlebarSeparatorStyle = .none
    alphaValue = 0

    // Hide all traffic light buttons
    standardWindowButton(.closeButton)?.isHidden = true
    standardWindowButton(.miniaturizeButton)?.isHidden = true
    standardWindowButton(.zoomButton)?.isHidden = true

    contentView = NSHostingView(
      rootView: FloatingPanelRootView(
        content: view(),
        onWindowDragEnded: { [weak self] in
          self?.saveWindowPosition()
        }
      )
    )
    applyRoundedCorners()
  }

  // Explicit (empty) deinit works around a Swift 6.2/6.3 optimizer crash in
  // EarlyPerfInliner that triggers on the compiler-synthesized deinit of this
  // NSPanel subclass when building with -O.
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
    fadeToken += 1
    let token = fadeToken

    // Start from the current alpha. If a fade-out was interrupted, this
    // continues from where it stopped instead of jumping to zero.
    let fromAlpha = alphaValue
    alphaValue = fromAlpha

    let size = Defaults[.windowSize]
    let miniumHeight: CGFloat = AppState.shared.popup.minimumHeight
    let preview = AppState.shared.preview
    preview.cancelAnimations()
    if preview.state != .closed { preview.state = .closed }
    // The main panel never includes the drawer width.
    let finalWidth = preview.contentWidth.rounded()
    let finalHeight = max(min(height, size.height), miniumHeight)
    setContentSize(NSSize(width: finalWidth, height: finalHeight))
    setFrameOrigin(popupPosition.origin(size: frame.size, statusBarButton: statusBarButton))
    ignoresMouseEvents = false
    orderFrontRegardless()
    makeKey()
    isPresented = true

    if popupPosition == .statusItem {
      DispatchQueue.main.async {
        self.statusBarButton?.isHighlighted = true
      }
    }

    NSAnimationContext.runAnimationGroup { context in
      context.duration = popupFadeInDuration
      context.timingFunction = CAMediaTimingFunction(name: .linear)
      self.animator().alphaValue = 1
    } completionHandler: {
      let panel = AppState.shared.appDelegate?.panel
      guard let panel, panel.fadeToken == token else { return }
      panel.alphaValue = 1
    }
  }

  func verticallyResize(to newHeight: CGFloat) {
    var newSize = frame.size
    newSize.height = newHeight
    var newOrigin = frame.origin
    newOrigin.y += (frame.height - newSize.height)
    let target = NSRect(origin: newOrigin, size: newSize)

    // Never run a second frame animation while the drawer is moving; two
    // concurrent window animations were a source of visible jitter.
    guard !AppState.shared.preview.state.isAnimating else {
      setFrame(target, display: true)
      return
    }

    NSAnimationContext.runAnimationGroup { (context) in
      context.duration = 0.2
      animator().setFrame(target, display: true)
    }
  }

  func determinePreviewPlacement() {
    // Placement is locked to the left; moving the panel must not flip the
    // drawer to the other side.
    AppState.shared.preview.placement = .left
  }

  func saveWindowPosition() {
    if let screenFrame = screen?.visibleFrame {
      // Only store the size of the window without the preview
      let width = AppState.shared.preview.contentWidth

      let anchorX = frame.minX + width / 2 - screenFrame.minX
      let anchorY = frame.maxY - screenFrame.minY
      Defaults[.windowPosition] = NSPoint(x: anchorX / screenFrame.width, y: anchorY / screenFrame.height)
    }
  }

  func saveWindowFrame(frame: NSRect) {
    Defaults[.windowSize] = frame.size
    saveWindowPosition()
  }

  func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
    let preview = AppState.shared.preview

    if inLiveResize && preview.resizingMode == .none {
      let screenPoint = NSEvent.mouseLocation
      let windowPoint = convertPoint(fromScreen: screenPoint)
      // The divider is near the left edge of the window in left-anchored mode.
      let dividerX = preview.state == .open
        ? preview.effectivePreviewWidth + SlideoutController.previewGap / 2
        : 0
      if windowPoint.x <= dividerX && preview.state == .open {
        preview.startResize(mode: .slideout)
      } else {
        preview.startResize(mode: .content)
      }
    }

    var finalFrameSize = frameSize
    var minContent = preview.minimumContentWidth
    var minPreview = 0.0

    if inLiveResize && preview.resizingMode != .none {
      if preview.resizingMode == .content && preview.state == .open {
        minPreview = preview.slideoutWidth + SlideoutController.previewGap
      }
      if preview.resizingMode == .slideout {
        minPreview = preview.minimumSlideoutWidth + SlideoutController.previewGap
        minContent = preview.contentWidth
      }
    }
    finalFrameSize.width = max(finalFrameSize.width, minContent + minPreview)

    if !AppState.shared.preview.state.isAnimating {
      var size = frame.size
      // Only store the size of the window without the preview
      size.width = AppState.shared.preview.contentWidth
      saveWindowFrame(frame: NSRect(origin: frame.origin, size: size))
    }

    let minimumHeight = AppState.shared.popup.minimumHeight
    finalFrameSize.height = max(finalFrameSize.height, minimumHeight)

    return finalFrameSize
  }

  func windowWillMove(_ notification: Notification) {
    determinePreviewPlacement()
  }

  func windowDidMove(_ notification: Notification) {
    determinePreviewPlacement()
  }

  func windowWillStartLiveResize(_ notification: Notification) {
    AppState.shared.preview.cancelAutoOpen()
  }

  func windowDidEndLiveResize(_ notification: Notification) {
    AppState.shared.preview.startAutoOpen()
    AppState.shared.preview.endResize()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    AppState.shared.preview.enableAutoOpen()

    if AppState.shared.navigator.leadHistoryItem != nil {
      AppState.shared.preview.startAutoOpen()
    }
  }

  func windowDidResignKey(_ notification: Notification) {
    AppState.shared.preview.disableAutoOpen()
  }

  // Close automatically when out of focus, e.g. outside click.
  override func resignKey() {
    super.resignKey()
    // Don't hide while a modal interaction from this panel is active.
    if NSApp.alertWindow == nil && !AppState.shared.suppressPopupAutoClose {
      close()
    }
  }

  override func close() {
    // Ignore duplicate closes while a fade-out is already running.
    guard isPresented else { return }

    fadeToken += 1
    let token = fadeToken
    let appState = AppState.shared

    // Release keyboard focus and event handling immediately. Copy/paste and
    // outside clicks must not wait for the 0.15s fade to finish.
    isPresented = false
    if isKeyWindow {
      super.resignKey()
    }
    ignoresMouseEvents = true
    statusBarButton?.isHighlighted = false
    appState.preview.cancelAutoOpen()
    appState.preview.cancelFadeAnimations()
    onClose()

    // Keep the preview mounted so it fades out together with the main panel.
    let fromAlpha = alphaValue
    alphaValue = fromAlpha

    NSAnimationContext.runAnimationGroup { context in
      context.duration = popupFadeOutDuration
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      self.animator().alphaValue = 0
    } completionHandler: {
      let panel = AppState.shared.appDelegate?.panel
      guard let panel, panel.fadeToken == token else { return }
      panel.finishClose()
    }
  }

  /// Close synchronously for actions that send a synthetic Cmd+V right after
  /// (e.g. double-click paste). Waiting for the fade to finish can leave this
  /// panel as key window, so Cmd+V is delivered to Maccy instead of the target
  /// application. Focus must be released before `Clipboard.paste()` posts.
  func closeImmediately() {
    guard isPresented else { return }

    fadeToken += 1
    let appState = AppState.shared
    isPresented = false
    if isKeyWindow {
      super.resignKey()
    }
    ignoresMouseEvents = true
    statusBarButton?.isHighlighted = false
    appState.preview.cancelAutoOpen()
    appState.preview.cancelFadeAnimations()
    onClose()
    finishClose()
  }

  private func finishClose() {
    super.close()
    alphaValue = 0
    ignoresMouseEvents = false

    let appState = AppState.shared
    appState.preview.state = .closed
    appState.isEditingItem = false
    appState.editingItemID = nil
    appState.navigator.isDragAndDropInProgress = false
    appState.navigator.isManualMultiSelect = false
  }

  // Allow text inputs inside the panel can receive focus
  override var canBecomeKey: Bool {
    return true
  }
}

private struct FloatingPanelRootView<Content: View>: View {
  @State private var appState = AppState.shared

  let content: Content
  let onWindowDragEnded: () -> Void

  /// Resolve the stable edit target ID (set by the preview toolbar) into the
  /// actual item. The sheet must be hosted here, on the stable window root:
  /// the preview toolbar lives in a nested NSHostingView that is rebuilt on
  /// every drawer refresh, which discarded a local @State sheet instantly.
  private var editingItemBinding: Binding<HistoryItemDecorator?> {
    Binding(
      get: {
        guard let id = appState.editingItemID else { return nil }
        return appState.history.items.first { $0.id == id }
      },
      set: { item in
        guard item == nil else { return }
        appState.editingItemID = nil
        appState.isEditingItem = false
        PreviewToolbarDebug.log("DATA edit sheet dismissed")
      }
    )
  }

  var body: some View {
    content
      // The safe area is ignored because the title bar still interferes with the geometry
      .ignoresSafeArea()
      .gesture(
        DragGesture()
          .onEnded { _ in
            onWindowDragEnded()
          }
      )
      .sheet(item: editingItemBinding) { item in
        ItemEditorView(for: item)
      }
  }
}
