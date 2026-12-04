import AppKit
import SwiftUI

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

  func makeNSView(context: Context) -> NSHostingView<AnyView> {
    let view = NSHostingView(rootView: hostedView(context))
    view.wantsLayer = true
    view.alphaValue = 1
    controller.slideoutContainerView = view
    return view
  }

  func updateNSView(_ nsView: NSHostingView<AnyView>, context: Context) {
    nsView.rootView = hostedView(context)
    if !controller.state.isAnimating {
      nsView.alphaValue = 1
    }
  }

  static func dismantleNSView(
    _ nsView: NSHostingView<AnyView>,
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
            // In right-to-left layout the divider sits to the left of the
            // content; dragging it left makes the preview wider.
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

      SlideoutHost(controller: controller, content: slideout())
      .environment(\.layoutDirection, .leftToRight)
      // A hard frame (no .fixedSize) is essential. NSHostingView's intrinsic
      // content size can be much larger than the drawer (large images/long
      // text); .fixedSize made the view lay out at that intrinsic width while
      // the outer .clipped() only clipped drawing, not hit-testing. The
      // toolbar's visible position then differed from its click target, so
      // pin/edit/delete appeared dead. Constrain the host to the exact drawer
      // width instead, matching the original implementation's maxWidth rule.
      .frame(
        width: controller.effectivePreviewWidth.rounded(),
        alignment: .leading
      )
      .clipped()
      // Match the original rule: only a fully closed drawer is inert. A
      // cancelled or in-flight animation must not disable the toolbar.
      .allowsHitTesting(controller.state != .closed)
    }
    // Right-to-left HStack puts the first child (the main panel) on the right
    // and the preview on the left, with their shared edge held fixed.
    .environment(\.layoutDirection, .rightToLeft)
    .fixedSize(horizontal: true, vertical: false)
  }
}
