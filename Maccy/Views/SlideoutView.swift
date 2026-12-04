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
      // mouseMoved is essential: if the drawer expands while the pointer is
      // already sitting over a toolbar button, mouseEntered is never delivered
      // and the panel would keep isMovableByWindowBackground = true, turning
      // the first click into a window drag. mouseMoved re-syncs the flag while
      // the pointer rests anywhere inside the preview.
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    hoverArea = area
  }

  /// Maccy is an LSUIElement and the panel is a `.nonactivatingPanel`. After a
  /// hotkey opens it, AppKit can still treat the app as inactive and consume
  /// the very first mouse-down as an activation click instead of delivering it
  /// to the view. Clicking a list row first masked this: that click became the
  /// activation click, so every later toolbar click worked. Accept the first
  /// mouse here so a direct click on a toolbar button fires on the first press.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    PreviewToolbarDebug.log("HIT acceptsFirstMouse -> true")
    return true
  }

  override func mouseEntered(with event: NSEvent) {
    AppState.shared.appDelegate?.panel.isMovableByWindowBackground = false
    super.mouseEntered(with: event)
  }

  override func mouseExited(with event: NSEvent) {
    // Never re-enable background dragging while the drawer is visible. The
    // window frame changes during the open animation, which can deliver a
    // spurious mouseExited even while the pointer is over the toolbar. Doing
    // so made the first toolbar click turn into a window drag.
    if AppState.shared.preview.state == .closed {
      AppState.shared.appDelegate?.panel.isMovableByWindowBackground = true
    }
    super.mouseExited(with: event)
  }

  override func mouseMoved(with event: NSEvent) {
    // Keep the drag flag correct even when the pointer was already inside the
    // drawer before it opened (no mouseEntered in that case).
    if AppState.shared.preview.state != .closed,
       let panel = AppState.shared.appDelegate?.panel,
       panel.isMovableByWindowBackground {
      panel.isMovableByWindowBackground = false
    }
    super.mouseMoved(with: event)
  }

  override func mouseDown(with event: NSEvent) {
    // Last-resort guarantee: never let AppKit interpret a toolbar click as a
    // window drag. Set the flag synchronously before the hit-test proceeds.
    AppState.shared.appDelegate?.panel.isMovableByWindowBackground = false

    // Confirm the click actually reaches the preview's AppKit host. This is the
    // first link in the hit-test -> callback -> data -> UI debug chain.
    let p = convert(event.locationInWindow, from: nil)
    let panel = AppState.shared.appDelegate?.panel
    let hostFrame = frame
    let winFrame = panel?.frame ?? .zero
    let hitView = panel?.contentView?.hitTest(event.locationInWindow)
    let hitClassName = hitView.map { String(describing: type(of: $0)) } ?? "nil"
    PreviewToolbarDebug.log(
      "HIT preview host mouseDown local=\(String(format: "%.0f", Double(p.x))),\(String(format: "%.0f", Double(p.y))) host=\(String(format: "%.0f", Double(hostFrame.origin.x))),\(String(format: "%.0f", Double(hostFrame.origin.y))),\(String(format: "%.0f", Double(hostFrame.width))),\(String(format: "%.0f", Double(hostFrame.height))) win=\(String(format: "%.0f", Double(winFrame.origin.x))),\(String(format: "%.0f", Double(winFrame.origin.y))),\(String(format: "%.0f", Double(winFrame.width))) state=\(AppState.shared.preview.state) movable=\(panel?.isMovableByWindowBackground ?? false) key=\(panel?.isKeyWindow ?? false) appActive=\(NSApp.isActive) hit=\(hitClassName)"
    )
    super.mouseDown(with: event)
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
    // Pure left-to-right layout. The original build used LTR and its toolbar
    // worked. Forcing .rightToLeft on this HStack mirrored the coordinate
    // space of the nested NSHostingView: the buttons rendered in the right
    // place but hit-testing resolved to mirrored x coordinates, so no click
    // ever reached them. To pin the drawer on the left we instead reverse the
    // *physical* order of the children (preview, divider, main panel) while
    // keeping every view in a normal LTR coordinate space.
    HStack(spacing: 0) {
      // Preview drawer on the left.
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

      resizeDivider()

      // Main panel on the right, anchored to the window's trailing edge.
      VStack(spacing: 0) {
        content()
      }
      .environment(\.layoutDirection, .leftToRight)
      .frame(width: controller.contentWidth.rounded(), alignment: .leading)
      .fixedSize(horizontal: true, vertical: false)
    }
    .environment(\.layoutDirection, .leftToRight)
    .fixedSize(horizontal: true, vertical: false)
  }
}
