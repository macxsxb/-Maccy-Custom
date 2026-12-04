import AppKit
import SwiftUI

/// A hosting view for the preview that keeps window-background dragging out of
/// the drawer while the pointer is over it. The panel uses
/// `isMovableByWindowBackground = true`; if that stays enabled, AppKit treats a
/// click on the toolbar as a window drag and the button never receives it.
/// SwiftUI's `.onHover` workaround is not reliable inside a nested hosting
/// view, so AppKit tracking areas are used here as a deterministic fallback.
private final class PreviewHostingView<Content: View>: NSHostingView<Content> {
  private var hoverArea: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverArea {
      removeTrackingArea(hoverArea)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    hoverArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    AppState.shared.appDelegate?.panel.isMovableByWindowBackground = false
    super.mouseEntered(with: event)
  }

  override func mouseExited(with event: NSEvent) {
    AppState.shared.appDelegate?.panel.isMovableByWindowBackground = true
    super.mouseExited(with: event)
  }

  // Explicit (empty) deinit works around the Swift 6.2/6.3 -O optimizer
  // crash on synthesized deinit of NSView subclasses.
  deinit {}
}

/// Keeps a stable AppKit host for the preview so the fade preference (when
/// enabled) can be animated in the same NSAnimationContext as the drawer
/// frame. No alpha animation happens here; it is driven by the controller.
private struct SlideoutHost<Hosted: View>: NSViewRepresentable {
  let controller: SlideoutController
  let content: Hosted

  func makeCoordinator() -> SlideoutController { controller }

  /// The nested hosting view does not inherit SwiftUI environment values on its
  /// own. Re-inject the values the preview depends on so localized strings and
  /// shared navigation state stay identical to the main panel.
  private func hostedView(_ context: Context) -> AnyView {
    AnyView(
      content
        .environment(AppState.shared)
        .environment(\.locale, context.environment.locale)
        .environment(\.layoutDirection, .leftToRight)
    )
  }

  func makeNSView(context: Context) -> PreviewHostingView<AnyView> {
    let view = PreviewHostingView(rootView: hostedView(context))
    view.wantsLayer = true
    view.alphaValue = 1
    controller.slideoutContainerView = view
    return view
  }

  func updateNSView(_ nsView: PreviewHostingView<AnyView>, context: Context) {
    nsView.rootView = hostedView(context)
    if !controller.state.isAnimating {
      nsView.alphaValue = 1
    }
  }

  static func dismantleNSView(
    _ nsView: PreviewHostingView<AnyView>,
    coordinator: SlideoutController
  ) {
    if coordinator.slideoutContainerView === nsView {
      coordinator.slideoutContainerView = nil
    }
  }
}

/// The preview is a drawer pinned to the left edge of the main panel.
///
/// Layout is intentionally static: content, divider and preview keep their
/// final widths for the whole toggle. Only the window frame moves, so the
/// window itself clips the preview and reveals it continuously from right to
/// left. There is no SwiftUI animation competing with the AppKit frame
/// animation, and no per-frame re-layout of text or images.
struct SlideoutView<Content, Slideout>: View
where Content: View, Slideout: View {
  let controller: SlideoutController

  @ViewBuilder var content: () -> Content
  @ViewBuilder var slideout: () -> Slideout

  @ViewBuilder
  private func resizeDivider() -> some View {
    Divider()
      .padding(.vertical)
      // macOS 26 broke gestures if no background is present.
      .background(Color.white.opacity(0.001))
      .excludeFromWindowMovableByBackground()
      .onHover { inside in
        if inside {
          if #available(macOS 15.0, *) {
            NSCursor.columnResize.push()
          } else {
            NSCursor.resizeLeftRight.push()
          }
        } else {
          NSCursor.pop()
        }
      }
      .gesture(
        DragGesture()
          .onChanged { value in
            guard let window = controller.nswindow else { return }
            // Preview sits to the left: dragging the divider left widens it.
            let maxPreview = max(
              controller.minimumSlideoutWidth,
              window.frame.width - controller.minimumContentWidth - Popup.previewGap
            )
            controller.slideoutWidth = min(
              max(
                controller.minimumSlideoutWidth,
                controller.slideoutResizeWidth - value.translation.width
              ),
              maxPreview
            )
            controller.contentWidth = window.frame.width
              - controller.slideoutWidth
              - Popup.previewGap
            controller.syncWindowFrameForResize()
          }
          .onEnded { _ in
            controller.slideoutWidth = controller.slideoutResizeWidth
            controller.contentWidth = controller.contentResizeWidth
            controller.syncWindowFrameForResize()
          }
      )
      .disabled(controller.state != .open)
      .frame(width: Popup.previewGap)
  }

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        content()
      }
      .environment(\.layoutDirection, .leftToRight)
      .frame(width: controller.contentWidth.rounded(), alignment: .leading)
      .fixedSize(horizontal: true, vertical: false)

      resizeDivider()

      // Wrap the AppKit host in a SwiftUI VStack and apply frame/clipping/
      // hit-testing to the wrapper, matching the original, verified layout.
      // Applying .clipped() directly to an NSViewRepresentable makes SwiftUI
      // install a clipping layer on the NSHostingView that breaks mouse
      // hit-testing: the toolbar buttons render but never receive clicks.
      VStack(spacing: 0) {
        SlideoutHost(controller: controller, content: slideout())
      }
      .environment(\.layoutDirection, .leftToRight)
      .frame(
        width: controller.effectivePreviewWidth.rounded(),
        alignment: .leading
      )
      .clipped()
      // Only a fully closed drawer is inert. A cancelled or in-flight
      // animation must not disable the toolbar.
      .allowsHitTesting(controller.state != .closed)
    }
    // Right-to-left HStack puts the first child (the main panel) on the right
    // and the preview on the left, with their shared edge held fixed.
    .environment(\.layoutDirection, .rightToLeft)
    .fixedSize(horizontal: true, vertical: false)
  }
}
