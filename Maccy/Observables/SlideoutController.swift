import AppKit
import Defaults
import Logging
import Observation
import SwiftUI

// How the preview layer appears and disappears.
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

// Same fade timing as TopTab's switch bar: 0.2s in / 0.15s out with
// easeInEaseOut. The slide style keeps its original frame animation.
let previewFadeInDuration: TimeInterval = 0.2
let previewFadeOutDuration: TimeInterval = 0.15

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
  static let animationDuration = 0.25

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
      onContentResize(_contentWidth)
    }
  }
  private var _slideoutWidth: CGFloat = 400
  var slideoutWidth: CGFloat {
    get { return _slideoutWidth }
    set {
      _slideoutWidth = max(minimumSlideoutWidth, newValue).rounded()
      onSlideoutResize(_slideoutWidth)
    }
  }

  var placement: SlideoutPlacement = .right
  var state: SlideoutState = .closed
  var resizingMode: ResizingMode = .none

  /// The AppKit view hosting the slideout. Fade mode animates its `alphaValue`
  /// with NSAnimationContext (Core Animation), matching TopTab's crossfade.
  /// Animating SwiftUI `.opacity()` here re-evaluates the view tree per frame.
  weak var slideoutContainerView: NSView?
  // Preview animation style is user-selectable in Appearance preferences.
  var usesFadeAnimation: Bool { Defaults[.previewAnimation] == .fade }
  private var fadeToken: UInt = 0

  var nswindow: NSWindow? {
    return AppState.shared.appDelegate?.panel
  }

  private var windowAnimationOrigin: CGPoint?
  private var windowAnimationOriginBaseState: SlideoutState = .closed

  private var autoOpenTask: Task<Void, Never>?
  private var autoOpenSuppressed = false
  private var autoOpenEnabled = true

  init(onContentResize: @escaping (CGFloat) -> Void, onSlideoutResize: @escaping (CGFloat) -> Void) {
    self.onContentResize = onContentResize
    self.onSlideoutResize = onSlideoutResize
  }

  private func togglePreviewStateWithAnimation(windowFrame: NSRect) {
    let newValue = state.toggleWithAnimation()
    if !state.isAnimating && newValue.isAnimating {
      contentAnimationWidth = contentWidth
      windowAnimationOrigin = windowFrame.origin
      windowAnimationOriginBaseState = state
    }
    state = newValue
  }

  func computePlacement(window: NSWindow, for size: NSSize) -> SlideoutPlacement {
    guard let screen = window.screen?.frame else { return placement }
    let windowFrame = window.frame
    if windowFrame.minX + size.width > screen.maxX {
      return .left
    } else {
      return .right
    }
  }

  func computeSizeWithPreview(_ size: NSSize, state newState: SlideoutState) -> NSSize {
    var newSize = size
    if newState.isOpen {
      newSize.width += slideoutWidth
    }
    let popup = AppState.shared.popup
    newSize.height = popup.preferredHeight(for: popup.height)
    return newSize
  }

  func togglePreview(trigger: SlideoutToggleTrigger = .manual) {
    if !state.isOpen {
      let navigator = AppState.shared.navigator
      guard navigator.leadHistoryItem != nil || navigator.pasteStackSelected else { return }
    }

    if trigger == .manual {
      if state.isOpen {
        autoOpenSuppressed = true
      } else {
        autoOpenSuppressed = false
      }
    }

    cancelAutoOpen()

    if usesFadeAnimation {
      togglePreviewWithFade()
    } else {
      togglePreviewWithSlide()
    }
  }

  private func togglePreviewWithSlide() {
    // Switching from fade back to slide must leave the preview fully opaque.
    slideoutContainerView?.alphaValue = 1

    withAnimation(.easeInOut(duration: Self.animationDuration), completionCriteria: .removed) {
      if let window = nswindow {
        togglePreviewStateWithAnimation(windowFrame: window.frame)
        var newSize = window.frame.size
        newSize.width = contentWidth
        newSize = computeSizeWithPreview(newSize, state: self.state)
        if state.isOpen {
          placement = computePlacement(window: window, for: newSize)
        }

        let expectedAnimationState = state
        NSAnimationContext.runAnimationGroup { (context) in
          var newOrigin = windowAnimationOrigin ?? window.frame.origin
          newOrigin.y += (window.frame.height - newSize.height)

          if placement == .left {
            if windowAnimationOriginBaseState == .closed && state.isOpen {
              newOrigin.x -= slideoutWidth
            } else if windowAnimationOriginBaseState == .open
              && !state.isOpen {
              newOrigin.x += slideoutWidth
            }
            // Otherwise the base is the desired position
          }
          context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
          context.completionHandler = {
            if self.state == expectedAnimationState {
              self.state = expectedAnimationState.animationDone()
            }
          }
          context.duration = Self.animationDuration
          window.animator().setFrame(
            NSRect(origin: newOrigin, size: newSize),
            display: true
          )
        }
      }
    } completion: {
    }
  }

  // The window frame changes in one step; only opacity animates. The alpha
  // animation itself is owned by SlideoutAlphaHost and driven directly from
  // `state`, so it always runs after SwiftUI has mounted the hosting view.
  // Animating it from here raced view creation and left the preview at alpha 0.
  private func togglePreviewWithFade() {
    guard let window = nswindow else { return }

    fadeToken += 1
    let token = fadeToken
    let opening = !state.isOpen

    togglePreviewStateWithAnimation(windowFrame: window.frame)
    let expectedState = state

    var newSize = window.frame.size
    newSize.width = contentWidth
    newSize = computeSizeWithPreview(newSize, state: expectedState)
    if expectedState.isOpen {
      placement = computePlacement(window: window, for: newSize)
    }

    var newOrigin = windowAnimationOrigin ?? window.frame.origin
    newOrigin.y += (window.frame.height - newSize.height)
    if placement == .left {
      if windowAnimationOriginBaseState == .closed && expectedState.isOpen {
        newOrigin.x -= slideoutWidth
      } else if windowAnimationOriginBaseState == .open && !expectedState.isOpen {
        newOrigin.x += slideoutWidth
      }
    }
    let targetFrame = NSRect(origin: newOrigin, size: newSize)

    // Grow/shrink the window in a single step, never per frame.
    if opening {
      window.setFrame(targetFrame, display: true)
    }

    // Precompute outside the @Sendable completion: comparing isolated enum
    // conformances there is not allowed under strict concurrency.
    let finalState = expectedState.animationDone()
    let duration = opening ? previewFadeInDuration : previewFadeOutDuration

    // The hosting view fades via its own `onChange`/`updateNSView` path. Here we
    // only advance state after the matching duration and reclaim the width on
    // close. A token invalidates stale completions on rapid toggles.
    DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
      let controller = AppState.shared.preview
      guard controller.fadeToken == token else { return }
      if !opening {
        controller.nswindow?.setFrame(targetFrame, display: true)
      }
      controller.state = finalState
    }
  }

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
  }

  /// Single-click preview: open the slideout for the current selection,
  /// independent of the auto-preview settings/suppression. No-op if already
  /// open, so it never acts as a toggle.
  func openPreviewIfNeeded() {
    guard !state.isOpen else { return }
    let navigator = AppState.shared.navigator
    guard navigator.leadHistoryItem != nil || navigator.pasteStackSelected else { return }
    togglePreview(trigger: .autoOpen)
  }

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

  /// Invalidates any in-flight fade completion. Called when the main panel
  /// closes so a stale preview callback cannot reopen the slideout afterwards.
  func cancelFadeAnimations() {
    fadeToken += 1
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
