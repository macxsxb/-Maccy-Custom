import AppKit
import Defaults
import Logging
import Observation
import SwiftUI

// How the preview layer appears and disappears. The drawer implementation is
// used for both styles; the preference only changes whether the revealed
// content crossfades, never the frame motion.
enum PreviewAnimation: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable {
  case fade
  case slide

  var id: Self { self }

  var description: String {
    switch self {
    case .fade:
      return NSLocalizedString("PreviewAnimationFade", tableName: "AppearanceSettings", comment: "")
    case .slide:
      return NSLocalizedString("PreviewAnimationSlide", tableName: "AppearanceSettings", comment: "")
    }
  }
}

enum SlideoutState {
  case opening
  case closing
  case open
  case closed

  var isAnimating: Bool {
    switch self {
    case .closed, .open:
      return false
    case .opening, .closing:
      return true
    }
  }

  var isOpen: Bool {
    switch self {
    case .open, .opening:
      return true
    case .closed, .closing:
      return false
    }
  }

  fileprivate func toggleWithAnimation() -> SlideoutState {
    switch self {
    case .open, .opening:
      return .closing
    case .closed, .closing:
      return .opening
    }
  }

  func animationDone() -> SlideoutState {
    switch self {
    case .open, .opening:
      return .open
    case .closed, .closing:
      return .closed
    }
  }
}

enum SlideoutPlacement {
  // The preview is always anchored to the left of the main panel.
  case left
  case right
}

enum SlideoutToggleTrigger {
  case autoOpen
  case manual
}

enum ResizingMode {
  case none
  case content
  case slideout
}

@Observable
class SlideoutController {
  let logger = Logger(label: "org.p0deje.Maccy")

  /// One frame animation drives the window, its background and the clip rect.
  /// Opening is a soft ease-out; closing is a smooth ease-in-out with no bounce.
  static let openDuration: TimeInterval = 0.25
  static let closeDuration: TimeInterval = 0.2

  /// Fixed gap between the preview's right edge and the main panel's left edge.
  static let previewGap: CGFloat = 8
  /// Used only when the visible screen cannot fit the preferred width.
  static let minimumEffectivePreviewWidth: CGFloat = 120

  let onContentResize: (CGFloat) -> Void
  let onSlideoutResize: (CGFloat) -> Void

  let minimumContentWidth: CGFloat = 200
  var contentResizeWidth: CGFloat = 0
  var contentAnimationWidth: CGFloat?

  let minimumSlideoutWidth: CGFloat = 200
  var slideoutResizeWidth: CGFloat = 0

  private var _contentWidth: CGFloat = 0
  var contentWidth: CGFloat {
    get { return _contentWidth }
    set {
      _contentWidth = max(minimumContentWidth, newValue).rounded()
      contentResizeWidth = _contentWidth
      onContentResize(_contentWidth)
    }
  }
  private var _slideoutWidth: CGFloat = 400
  var slideoutWidth: CGFloat {
    get { return _slideoutWidth }
    set {
      _slideoutWidth = max(minimumSlideoutWidth, newValue).rounded()
      slideoutResizeWidth = _slideoutWidth
      onSlideoutResize(_slideoutWidth)
    }
  }

  /// Width used by the SwiftUI preview tree. It is committed before a frame
  /// animation starts, so text/images are laid out once at the final size.
  private(set) var effectivePreviewWidth: CGFloat
  /// Kept for backwards compatibility; the drawer never flips sides.
  var placement: SlideoutPlacement = .left
  var state: SlideoutState = .closed
  var resizingMode: ResizingMode = .none

  weak var slideoutContainerView: NSView?
  var usesFadeAnimation: Bool { Defaults[.previewAnimation] == .fade }

  var nswindow: NSWindow? {
    return AppState.shared.appDelegate?.panel
  }

  private var animationToken: UInt = 0
  private var autoOpenTask: Task<Void, Never>?
  private var autoOpenSuppressed = false
  private var autoOpenEnabled = true

  init(onContentResize: @escaping (CGFloat) -> Void, onSlideoutResize: @escaping (CGFloat) -> Void) {
    self.onContentResize = onContentResize
    self.onSlideoutResize = onSlideoutResize
    self.effectivePreviewWidth = Defaults[.previewWidth].rounded()
  }

  // MARK: - Geometry

  /// The preview never flips to the right. Kept as a method so existing call
  /// sites stay simple while the placement rule lives in one place.
  func computePlacement(window: NSWindow, for size: NSSize) -> SlideoutPlacement {
    return .left
  }

  func computeSizeWithPreview(_ size: NSSize, state newState: SlideoutState) -> NSSize {
    var newSize = size
    newSize.width = contentWidth
    if newState.isOpen {
      newSize.width += Self.previewGap + effectivePreviewWidth
    }
    // Height is owned by Popup.resize; changing it here would add a second,
    // independent animation to the drawer.
    return newSize
  }

  /// How wide the preview can be without moving the main panel.
  ///
  /// The main panel's right edge is the anchor and never moves on toggle: the
  /// drawer only grows to the left. Moving the whole window here made a single
  /// click visibly shift the panel, which is exactly what must not happen.
  /// When the left side is tight we simply narrow the preview (it scrolls
  /// internally) instead of pushing the main panel around.
  private func fittedPreviewWidth(window: NSWindow) -> CGFloat {
    let screenFrame = window.screen?.visibleFrame
      ?? NSScreen.forPopup?.visibleFrame
      ?? NSScreen.main?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 4096, height: 2048)

    let mainPanelLeft = window.frame.maxX - contentWidth
    let roomLeft = max(0, mainPanelLeft - screenFrame.minX)
    // Reserve the gap first so even a narrow screen cannot overflow by it.
    let roomForPreview = max(0, roomLeft - Self.previewGap)

    let preferred = slideoutWidth
    // Never let the drawer push past the screen edge. On an unusually narrow
    // screen the preview becomes very small and scrolls inside.
    let width: CGFloat = roomForPreview >= Self.minimumEffectivePreviewWidth
      ? min(preferred, roomForPreview)
      : roomForPreview
    return width.rounded()
  }

  /// Called when the divider is dragged: the window must follow the new widths
  /// without animating, otherwise content would be clipped.
  func syncWindowFrameForResize() {
    guard let window = nswindow, state != .closed else { return }
    let width = contentWidth + Self.previewGap + slideoutWidth
    var frame = window.frame
    frame.origin.x = frame.maxX - width
    frame.size.width = width
    window.setFrame(frame, display: true)
    effectivePreviewWidth = slideoutWidth
  }

  // MARK: - Toggle

  func togglePreview(trigger: SlideoutToggleTrigger = .manual) {
    if !state.isOpen {
      let navigator = AppState.shared.navigator
      guard navigator.leadHistoryItem != nil || navigator.pasteStackSelected else { return }
    }

    if trigger == .manual {
      autoOpenSuppressed = state.isOpen
    }

    cancelAutoOpen()
    animateDrawer(opening: !state.isOpen)
  }

  /// Single-click preview: open for the current selection. Never toggles.
  func openPreviewIfNeeded() {
    guard !state.isOpen else { return }
    let navigator = AppState.shared.navigator
    guard navigator.leadHistoryItem != nil || navigator.pasteStackSelected else { return }
    togglePreview(trigger: .autoOpen)
  }

  private func animateDrawer(opening: Bool) {
    guard let window = nswindow else { return }

    // Invalidate any in-flight animation and any completion from it. A new
    // animation always starts from the frame currently on screen.
    animationToken += 1
    let token = animationToken

    // Size the drawer to the space actually available on the left, but keep
    // the main panel's right edge pinned. No window move: a single click must
    // never shift the panel, only extend the drawer to its left.
    effectivePreviewWidth = fittedPreviewWidth(window: window)

    let rightEdge = window.frame.maxX
    let totalWidth = opening
      ? contentWidth + Self.previewGap + effectivePreviewWidth
      : contentWidth

    var targetFrame = window.frame
    targetFrame.size.width = totalWidth
    targetFrame.origin.x = rightEdge - totalWidth

    state = opening ? .opening : .closing

    // Deterministic drag guard: as soon as the drawer is visible, the panel
    // must not treat a press on the preview as a window-background drag.
    // Hover tracking alone is not enough when the pointer is already resting
    // over a toolbar button while the drawer expands (no mouseEntered event).
    window.isMovableByWindowBackground = !opening

    if opening {
      // Let SwiftUI commit the final preview size once before the window frame
      // starts moving. Text and images then reveal through the window clip.
      Task { @MainActor in
        await Task.yield()
        self.applyDrawerFrame(token: token, opening: opening, targetFrame: targetFrame)
      }
    } else {
      applyDrawerFrame(token: token, opening: opening, targetFrame: targetFrame)
    }
  }

  private func applyDrawerFrame(token: UInt, opening: Bool, targetFrame: NSRect) {
    guard let window = nswindow, animationToken == token else { return }
    let duration = opening ? Self.openDuration : Self.closeDuration
    let easing = opening
      ? CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
      : CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.2, 1.0)

    // The fade preference, when enabled, is part of this same animation group
    // so content and clipping always share the drawer's progress.
    let container = slideoutContainerView
    if usesFadeAnimation {
      if opening { container?.alphaValue = 0 }
    } else {
      container?.alphaValue = 1
    }

    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      context.timingFunction = easing
      context.completionHandler = { [weak self] in
        guard let self, self.animationToken == token else { return }
        self.state = opening ? .open : .closed
      }
      window.animator().setFrame(targetFrame, display: true)
      if usesFadeAnimation {
        container?.animator().alphaValue = opening ? 1 : 0
      }
    }
  }

  /// Invalidates drawer work. Called when the panel closes so a stale
  /// completion cannot reopen or keep a preview alive.
  func cancelAnimations() {
    animationToken += 1
    // A cancelled callback must never leave the UI stuck in a transient state
    // (which would also disable the preview toolbar via hit-testing).
    if state.isAnimating {
      state = state.animationDone()
    }
  }

  // MARK: - Resizing

  func startResize(mode: ResizingMode) {
    logger.info("Starting resize with mode \(mode)")
    resizingMode = mode
    contentWidth = contentResizeWidth
    slideoutWidth = slideoutResizeWidth
  }

  func endResize() {
    logger.info("Ended resize. Mode was \(resizingMode)")
    switch resizingMode {
    case .none:
      return
    case .content:
      contentWidth = contentResizeWidth
    case .slideout:
      slideoutWidth = slideoutResizeWidth
    }
    resizingMode = .none
    syncWindowFrameForResize()
  }

  // MARK: - Auto open

  func startAutoOpen() {
    cancelAutoOpen()

    guard Defaults[.openPreviewAutomatically] else { return }
    guard autoOpenEnabled else { return }
    guard !autoOpenSuppressed else { return }
    guard !state.isOpen else { return }

    autoOpenTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(Defaults[.previewDelay]))
      guard !Task.isCancelled else { return }
      guard Defaults[.openPreviewAutomatically] else { return }

      if !state.isOpen {
        togglePreview(trigger: .autoOpen)
      }
    }
  }

  func cancelAutoOpen() {
    autoOpenTask?.cancel()
    autoOpenTask = nil
  }

  func cancelFadeAnimations() {
    cancelAnimations()
  }

  func enableAutoOpen() {
    autoOpenEnabled = true
  }

  func disableAutoOpen() {
    autoOpenEnabled = false
    cancelAutoOpen()
  }

  func resetAutoOpenSuppression() {
    autoOpenSuppressed = false
  }
}
