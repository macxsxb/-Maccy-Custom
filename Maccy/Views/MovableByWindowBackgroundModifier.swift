import SwiftUI

private struct ExcludeFromWindowMovableByBackgroundModifier: ViewModifier {
  @Environment(AppState.self) private var appState

  func body(content: Content) -> some View {
    content
      .onHover { inside in
        // Several excluded regions can be adjacent (toolbar -> preview). A
        // counter prevents one region's exit from re-enabling dragging while
        // the pointer is still inside the next one.
        if inside {
          appState.beginExcludedHover()
        } else {
          appState.endExcludedHover()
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
