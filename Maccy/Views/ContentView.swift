import Defaults
import SwiftData
import SwiftUI

struct ContentView: View {
  @State private var appState = AppState.shared
  @State private var modifierFlags = ModifierFlags()
  @State private var scenePhase: ScenePhase = .background

  @FocusState private var searchFocused: Bool

  var body: some View {
    ZStack {
      if #available(macOS 26.0, *) {
        GlassEffectView()
      } else {
        VisualEffectView()
      }

      KeyHandlingView(searchQuery: $appState.history.searchQuery, searchFocused: $searchFocused) {
        FixedPreviewView {
          HeaderView(searchFocused: $searchFocused)

          VStack(alignment: .leading, spacing: 0) {
            HistoryListView(
              searchQuery: $appState.history.searchQuery,
              searchFocused: $searchFocused
            )

            FooterView(footer: appState.footer)
          }
          .animation(.default.speed(3), value: appState.history.items)
          .animation(
            .default.speed(3),
            value: appState.history.pasteStack?.id
          )
          .padding(.horizontal, Popup.horizontalPadding)
          .onAppear {
            searchFocused = true
          }
          .onMouseMove {
            appState.navigator.isKeyboardNavigating = false
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .task {
        try? await appState.history.load()
        appState.ensurePreviewSelection()
      }
    }
    .animation(.easeInOut(duration: 0.2), value: appState.searchVisible)
    .environment(appState)
    .environment(modifierFlags)
    .environment(\.scenePhase, scenePhase)
    .onAppear {
      appState.ensurePreviewSelection()
    }
    .onChange(of: appState.history.items.count) {
      appState.ensurePreviewSelection()
    }
    .onChange(of: appState.isEditingItem) { _, isEditingItem in
      // A sheet's text controls otherwise remain the logical focus target after
      // dismissal, preventing the popup's key handler from receiving shortcuts.
      searchFocused = !isEditingItem
    }
    .onChange(of: scenePhase) { _, newPhase in
      guard newPhase == .active else { return }
      appState.ensurePreviewSelection()
    }
    // FloatingPanel is not a scene, so let's implement custom scenePhase..
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
      guard !appState.isEditingItem else { return }

      if let window = $0.object as? NSWindow,
         let bundleIdentifier = Bundle.main.bundleIdentifier,
         window.identifier == NSUserInterfaceItemIdentifier(bundleIdentifier) {
        scenePhase = .active
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
      guard !appState.isEditingItem else { return }

      if let window = $0.object as? NSWindow,
         let bundleIdentifier = Bundle.main.bundleIdentifier,
         window.identifier == NSUserInterfaceItemIdentifier(bundleIdentifier) {
        scenePhase = .background
      }
    }
  }
}

/// Permanent two-column layout. The preview is always the left column; the
/// original Maccy list remains the right column. No state here can collapse,
/// animate or move either column.
private struct FixedPreviewView<Content: View>: View {
  @Environment(AppState.self) private var appState
  @ViewBuilder var content: () -> Content

  var body: some View {
    HStack(spacing: 0) {
      PreviewPaneView()
        .frame(width: Popup.previewWidth, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)

      Divider()
        .frame(width: Popup.dividerWidth)
        .excludeFromWindowMovableByBackground()

      VStack(spacing: 0) {
        content()
      }
      .environment(\.layoutDirection, .leftToRight)
      .frame(minWidth: appState.preview.minimumContentWidth, maxWidth: .infinity, alignment: .leading)
      .layoutPriority(1)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }
}

private struct PreviewPaneView: View {
  @Environment(AppState.self) private var appState
  /// Cache the settled record directly instead of searching `history.items`
  /// by id on every body evaluation (which is O(N) on every hover/scroll pass).
  @State private var settledItem: HistoryItemDecorator?

  private var candidateItem: HistoryItemDecorator? { appState.toolbarItems.first }

  /// Hover changes the candidate on every row crossed while scrolling. Debounce
  /// which record actually rebuilds the preview so fast scrolls coalesce into a
  /// single update for the record under the pointer at rest. `.task(id:)` also
  /// cancels a pending settle when a newer id arrives, so stale content is
  /// never queued. The first frame still uses the candidate for zero delay.
  private var previewItem: HistoryItemDecorator? {
    guard let candidateItem else { return nil }
    if let settledItem, settledItem.id == candidateItem.id {
      return settledItem
    }
    return candidateItem
  }

  var body: some View {
    VStack(spacing: 0) {
      // Fixed top toolbar. It never scrolls and keeps its height across
      // record changes, so switching records cannot move the two columns.
      ToolbarView()

      Divider()
        .padding(.horizontal, Popup.horizontalPadding)
        .padding(.top, Popup.verticalPadding)

      // The preview owns the remaining height. There is deliberately no outer
      // ScrollView here: the preview manages its own scrollable body and pins
      // the metadata footer to the bottom (see PreviewItemView).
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
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .excludeFromWindowMovableByBackground()
    .task(id: candidateItem?.id) {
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
        .font(.system(size: 28, weight: .light))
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

#Preview {
  ContentView()
    .environment(\.locale, .init(identifier: "en"))
    .modelContainer(Storage.shared.container)
}
