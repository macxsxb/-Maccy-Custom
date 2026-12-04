import AppKit
import SwiftUI

/// Keeps a stable AppKit host for the preview so the fade preference (when
/// enabled) can be animated in the same NSAnimationContext as the drawer
/// frame. No alpha animation happens here; it is driven by the controller.
private struct SlideoutHost<Hosted: View>: NSViewRepresentable {
  let controller: SlideoutController
  let content: Hosted

  func makeCoordinator() -> SlideoutController { controller }

  func makeNSView(context: Context) -> NSHostingView<Hosted> {
    let view = NSHostingView(rootView: content)
    view.wantsLayer = true
    view.alphaValue = 1
    controller.slideoutContainerView = view
    return view
  }

  func updateNSView(_ nsView: NSHostingView<Hosted>, context: Context) {
    nsView.rootView = content
    if !controller.state.isAnimating {
      nsView.alphaValue = 1
    }
  }

  static func dismantleNSView(
    _ nsView: NSHostingView<Hosted>,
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

      SlideoutHost(controller: controller) {
        slideout()
      }
      .environment(\.layoutDirection, .leftToRight)
      .frame(width: controller.effectivePreviewWidth.rounded(), alignment: .leading)
      .fixedSize(horizontal: true, vertical: false)
      .clipped()
      .allowsHitTesting(controller.state == .open)
    }
    // Right-to-left HStack puts the first child (the main panel) on the right
    // and the preview on the left, with their shared edge held fixed.
    .environment(\.layoutDirection, .rightToLeft)
    .fixedSize(horizontal: true, vertical: false)
  }
}
