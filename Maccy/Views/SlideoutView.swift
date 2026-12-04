import AppKit
import SwiftUI

private struct ConditionalWidthModifier: ViewModifier {
  var width: CGFloat
  var condition: Bool

  func body(content: Content) -> some View {
    if condition {
      content
        .frame(width: width)
    } else {
      content
    }
  }
}

extension View {
  fileprivate func conditionalWidth(_ width: CGFloat, condition: Bool)
    -> some View {
    self.modifier(
      ConditionalWidthModifier(width: width, condition: condition)
    )
  }
}

/// Hosts the slideout in a real AppKit view so its alpha can be animated by
/// NSAnimationContext. SwiftUI's `.opacity()` would re-evaluate the view tree
/// every frame; this is the same Core Animation path TopTab uses for its bar.
private struct SlideoutAlphaHost<Hosted: View>: NSViewRepresentable {
  let controller: SlideoutController
  let content: Hosted

  init(controller: SlideoutController, @ViewBuilder content: () -> Hosted) {
    self.controller = controller
    self.content = content()
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator {
    var appliedAlpha: CGFloat = -1
    // Explicit (empty) deinit works around the Swift 6.2/6.3 -O optimizer
    // crash (EarlyPerfInliner) on synthesized deinit of this class.
    deinit {}
  }

  func makeNSView(context: Context) -> NSHostingView<Hosted> {
    let view = NSHostingView(rootView: content)
    view.wantsLayer = true
    view.alphaValue = targetAlpha
    context.coordinator.appliedAlpha = targetAlpha
    controller.slideoutContainerView = view
    return view
  }

  /// Derived from controller state so the fade is driven by SwiftUI updates
  /// (which happen only after the view is mounted), never by a pre-mount timer.
  /// In slide mode the preview stays fully opaque — only the frame moves.
  private var targetAlpha: CGFloat {
    if !controller.usesFadeAnimation { return 1 }
    return controller.state.isOpen ? 1 : 0
  }

  func updateNSView(_ nsView: NSHostingView<Hosted>, context: Context) {
    nsView.rootView = content
    let target = targetAlpha
    guard context.coordinator.appliedAlpha != target else { return }
    context.coordinator.appliedAlpha = target

    // Start from the current value so rapid close/open transitions blend
    // smoothly instead of snapping. NSAnimationContext animates the layer's
    // alpha on the compositor thread — no SwiftUI view re-evaluation per frame.
    let fromAlpha: CGFloat
    if let presentation = nsView.layer?.presentation() {
      fromAlpha = CGFloat(presentation.opacity)
    } else {
      fromAlpha = nsView.alphaValue
    }
    nsView.alphaValue = fromAlpha

    let duration = controller.state.isOpen
      ? previewFadeInDuration : previewFadeOutDuration
    // Fade-in is linear; fade-out uses easeOut so opacity settles near zero
    // instead of disappearing abruptly on the last frame.
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = duration
      ctx.timingFunction = target == 1
        ? CAMediaTimingFunction(name: .linear)
        : CAMediaTimingFunction(name: .easeOut)
      nsView.animator().alphaValue = target
    }
  }

  static func dismantleNSView(
    _ nsView: NSHostingView<Hosted>,
    coordinator: Coordinator
  ) {
    let controller = AppState.shared.preview
    if controller.slideoutContainerView === nsView {
      controller.slideoutContainerView = nil
    }
  }
}

struct SlideoutView<Content, Slideout>: View
where Content: View, Slideout: View {
  let controller: SlideoutController

  @ViewBuilder var content: () -> Content
  @ViewBuilder var slideout: () -> Slideout

  var leftToRight: Bool {
    return controller.placement == .right
  }
  var isAnimating: Bool {
    return controller.state.isAnimating
  }

  var isContentResizing: Bool {
    return controller.resizingMode == .content
  }
  var isSlideoutResizing: Bool {
    return controller.resizingMode == .slideout
  }

  @ViewBuilder
  private func resizeDivider() -> some View {
    Divider()
      .padding(.vertical)
      .padding(.horizontal, Popup.horizontalPadding)
      // macOS 26 broke gestures if no background is present.
      // The slight opcaity white background is a workaround
      .background(Color.white.opacity(0.001))
      .excludeFromWindowMovableByBackground()
      .onHover(perform: { inside in
        if inside {
          if #available(macOS 15.0, *) {
            NSCursor.columnResize.push()
          } else {
            NSCursor.resizeLeftRight.push()
          }
        } else {
          NSCursor.pop()
        }
      })
      .gesture(
        DragGesture()
          .onChanged({ value in
            if let window = controller.nswindow {
              controller.slideoutWidth = min(
                max(
                  controller.minimumSlideoutWidth,
                  controller.slideoutResizeWidth + (leftToRight ? -1 : 1)
                    * value.translation.width
                ),
                window.frame.width - controller.minimumContentWidth
              )
              controller.contentWidth = window.frame.width - controller.slideoutWidth
            }
          })
          .onEnded({ _ in
            controller.slideoutWidth = controller.slideoutResizeWidth
            controller.contentWidth = controller.contentResizeWidth
          })
      )
      .disabled(controller.state != .open)
      .frame(maxWidth: 0)
      .opacity(controller.state != .closed ? 1 : 0)
  }

  var body: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        content()
      }
      .environment(\.layoutDirection, .leftToRight)
      .frame(
        minWidth: controller.minimumContentWidth,
        idealWidth: !isContentResizing ? controller.contentWidth.rounded() : nil,
        alignment: .leading
      )
      .frame(
        width: !isContentResizing ? controller.contentWidth.rounded() : nil
      )
      .fixedSize(
        horizontal: isAnimating || isSlideoutResizing,
        vertical: false
      )
      .readWidth(controller, into: \.contentResizeWidth)

      resizeDivider()

      VStack(spacing: 0) {
        SlideoutAlphaHost(controller: controller) {
          Group {
            if controller.state != .closed {
              slideout()
            } else {
              EmptyView()
            }
          }
        }
        .frame(
          minWidth: controller.minimumSlideoutWidth,
          idealWidth: !isSlideoutResizing ? controller.slideoutWidth.rounded() : nil,
          maxWidth: !isSlideoutResizing ? controller.slideoutWidth.rounded() : nil,
          alignment: .leading
        )
        .conditionalWidth(
          controller.slideoutWidth.rounded(),
          condition: isAnimating
        )
        .transition(.identity)
      }
      .environment(\.layoutDirection, .leftToRight)
      .fixedSize(
        horizontal: isAnimating || isContentResizing,
        vertical: false
      )
      .frame(
        minWidth: controller.state != .open ? 0 : nil,
        maxWidth: controller.state == .closed ? 0 : nil,
        maxHeight: .infinity,
        alignment: .top
      )
      .clipped()
      // Prevent closed slideout from blocking hover events on content items (#1484)
      .allowsHitTesting(controller.state != .closed)
      .readWidth(controller, into: \.slideoutResizeWidth)
    }
    .environment(\.layoutDirection, leftToRight ? .leftToRight : .rightToLeft)
  }
}
