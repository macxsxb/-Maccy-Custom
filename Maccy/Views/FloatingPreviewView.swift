import Defaults
import SwiftUI

/// Content hosted by the floating preview panel. This mirrors the old fixed
/// left column: a fixed toolbar (pin / edit / delete), the scrollable preview
/// body, and a metadata footer pinned to the bottom. The debounced settled
/// record keeps fast hovering from rebuilding the preview for every row.
struct FloatingPreviewView: View {
  @Environment(AppState.self) private var appState

  @State private var settledItem: HistoryItemDecorator?

  private var candidateItem: HistoryItemDecorator? { appState.toolbarItems.first }

  private var previewItem: HistoryItemDecorator? {
    guard let candidateItem else { return nil }
    if let settledItem, settledItem.id == candidateItem.id {
      return settledItem
    }
    return candidateItem
  }

  var body: some View {
    GeometryReader { geo in
      VStack(spacing: 0) {
        ToolbarView()

        Divider()
          .padding(.horizontal, Popup.horizontalPadding)

        Group {
          if let item = previewItem {
            PreviewItemView(item: item)
              .id(item.id)
          } else if let pasteStack = appState.history.pasteStack,
                    appState.navigator.pasteStackSelected {
            PasteStackPreviewView(pasteStack: pasteStack)
          } else {
            EmptyPreviewView()
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
      .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
      .background(VisualEffectView())
    }
    .controlSize(.small)
    .task(id: candidateItem?.id) {
      // Resize the panel to fit the newly selected record. The main list
      // window is untouched.
      AppState.shared.floatingPreview.updateSize(for: candidateItem)
      guard let candidate = candidateItem else {
        settledItem = nil
        return
      }
      try? await Task.sleep(for: .milliseconds(45))
      guard !Task.isCancelled else { return }
      settledItem = candidate
    }
  }
}

private struct EmptyPreviewView: View {
  var body: some View {
    VStack(spacing: 8) {
      Image(systemName: "doc.on.clipboard")
        .font(.system(size: 26, weight: .light))
        .foregroundStyle(.secondary)
      Text("preview_empty", tableName: "Localizable")
        .font(.body)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    .allowsHitTesting(false)
  }
}
