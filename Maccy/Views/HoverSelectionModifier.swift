import SwiftUI

private struct HoverSelectionModifier: ViewModifier {
  @Environment(AppState.self) private var appState
  var id: UUID

  func body(content: Content) -> some View {
    content.onHover { hovering in
      // The fixed left pane must follow the row currently under the pointer.
      // Hover selection only changes navigator/preview state; it never copies.
      if hovering,
         !appState.navigator.isDragAndDropInProgress,
         !appState.navigator.isMultiSelectInProgress {
        appState.navigator.selectWithoutScrolling(id: id)
      }
    }
  }
}

extension View {
  func hoverSelectionId(_ id: UUID) -> some View {
    modifier(HoverSelectionModifier(id: id))
  }
}
