import SwiftUI

private struct ExcludeFromWindowMovableByBackgroundModifier: ViewModifier {
  func body(content: Content) -> some View {
    content
      .onHover { inside in
        // Use the singleton directly. The preview lives in a nested
        // NSHostingView whose SwiftUI environment is not guaranteed to hold
        // AppState; reading it from @Environment could resolve to a different
        // instance with a nil appDelegate, leaving window dragging enabled and
        // swallowing every toolbar click.
        if let window = AppState.shared.appDelegate?.panel {
          if inside {
            window.isMovableByWindowBackground = false
          } else if AppState.shared.preview.state == .closed {
            // A hover-exit from the divider or the pins list can happen while
            // the pointer is over the preview toolbar. Re-enabling dragging
            // there made the first toolbar click turn into a window drag.
            window.isMovableByWindowBackground = true
          }
        }
      }
  }
}

extension View {
  func excludeFromWindowMovableByBackground() -> some View {
    self.modifier(
      ExcludeFromWindowMovableByBackgroundModifier()
    )
  }
}
