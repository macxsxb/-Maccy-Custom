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
          window.isMovableByWindowBackground = !inside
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
