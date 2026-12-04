import Defaults
import Foundation
import KeyboardShortcuts
import OSLog
import SwiftUI

/// Full-chain debug logging for the preview toolbar. Writes to a plain file so
/// it can always be read (unified logging is not queryable on every setup):
///   cat /tmp/maccy-toolbar-debug.log
/// The chain is: HIT (AppKit mouse down) -> CALLBACK (button action) ->
/// ID (target record) -> DATA (model change) -> UI (view refresh).
enum PreviewToolbarDebug {
  private static let logger = Logger(subsystem: "org.p0deje.Maccy", category: "toolbar-debug")
  private static let fileURL = URL(fileURLWithPath: "/tmp/maccy-toolbar-debug.log")
  private static let lock = NSLock()

  static func log(_ message: String) {
    logger.notice("\(message, privacy: .public)")
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    lock.lock()
    defer { lock.unlock() }
    guard let data = line.data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: fileURL) {
      defer { try? handle.close() }
      try? handle.seekToEnd()
      try? handle.write(contentsOf: data)
    } else {
      try? data.write(to: fileURL, options: .atomic)
    }
  }
}

private struct KeyboardShortcutHelpModifier: ViewModifier {
  // A nil name produces help text without a keyboard shortcut substitution.
  let name: KeyboardShortcuts.Name?
  let key: String
  let tableName: String
  let comment: String = ""
  let replacementKey: String

  // Use the same localized description for visual help and the accessibility label.
  private var resolvedText: Text? {
    let localized = NSLocalizedString(key, tableName: tableName, comment: comment)
    guard let name else {
      return Text(localized)
    }
    guard let shortcut = KeyboardShortcuts.Shortcut(name: name) else {
      return nil
    }
    return Text(localized.replacingOccurrences(of: "{\(replacementKey)}", with: shortcut.description))
  }

  func body(content: Content) -> some View {
    if let resolvedText {
      content
        .help(resolvedText)
        .accessibilityLabel(resolvedText)
    } else {
      content
    }
  }
}

struct ToolbarButton<Label: View>: View {
  let action: @MainActor () -> Void
  let label: () -> Label

  var body: some View {
    Button(action: {
      PreviewToolbarDebug.log("BUTTON action fired")
      action()
    }) {
      label()
    }
    .buttonStyle(.plain)
    .frame(height: 23)
    // Do NOT toggle isMovableByWindowBackground from SwiftUI .onHover here.
    // The preview's AppKit tracking area (PreviewHostingView) is the single
    // authority: a SwiftUI onHover(false) on this small button could re-enable
    // window dragging while the pointer still sits over the toolbar, swallowing
    // the click. mouseDown in PreviewHostingView also forces the flag off.
    .simultaneousGesture(
      TapGesture().onEnded {
        PreviewToolbarDebug.log("BUTTON tap gesture ended")
      }
    )
  }

  func shortcutKeyHelp(
    name: KeyboardShortcuts.Name? = nil,
    key: String,
    tableName: String,
    replacementKey: String = ""
  ) -> some View {
    self.modifier(
      KeyboardShortcutHelpModifier(
        name: name,
        key: key,
        tableName: tableName,
        replacementKey: replacementKey
      )
    )
  }

}

struct ToolbarView: View {
  @State private var appState = AppState.shared

  @Namespace var unionNamespace

  /// Resolve the stable edit target ID into the item. The source of truth is
  /// AppState (not a local @State), because this toolbar lives in a nested
  /// NSHostingView whose rootView is rebuilt on every drawer refresh — a local
  /// @State is reset to nil immediately and the sheet never appears.
  private var editingItemBinding: Binding<HistoryItemDecorator?> {
    Binding(
      get: {
        guard let id = appState.editingItemID else { return nil }
        return appState.history.items.first { $0.id == id }
      },
      set: { item in
        guard item == nil else { return }
        appState.editingItemID = nil
        appState.isEditingItem = false
        PreviewToolbarDebug.log("DATA edit sheet dismissed")
      }
    )
  }

  enum Section: Hashable {
    case itemOptions
  }

  private var toolbarItems: [HistoryItemDecorator] {
    appState.toolbarItems
  }

  private var shouldUnpin: Bool {
    return toolbarItems.allSatisfy { $0.isPinned }
  }

  private var pinActionDisabled: Bool {
    return toolbarItems.contains { $0.isPinned }
      && toolbarItems.contains { !$0.isPinned }
  }

  private var selectedImageItem: HistoryItemDecorator? {
    guard toolbarItems.count == 1,
          let item = toolbarItems.first,
          item.hasImage else {
      return nil
    }

    return item
  }

  private var selectedImageText: String? {
    guard let item = selectedImageItem else {
      return nil
    }

    let text = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : item.title
  }

  private var editItemEnabled: Bool {
    guard toolbarItems.count == 1 else { return false }
    guard let item = toolbarItems.first else { return false }
    return item.hasPlainText || item.hasRichText || item.hasImage
  }

  private var editableItem: HistoryItemDecorator? {
    guard editItemEnabled else { return nil }
    return toolbarItems.first
  }

  /// Capture the exact state at the moment a toolbar button fires. This makes
  /// the "before vs after clicking a list row" difference directly observable:
  /// selection IDs, the preview's lead ID, the resolved toolbar target, the
  /// enabled flags, and whether the panel currently accepts key/mouse input.
  private func logToolbarState(_ action: String) {
    func shortIDs(_ items: [HistoryItemDecorator]) -> String {
      items.map { String($0.id.uuidString.prefix(8)) }.joined(separator: ",")
    }
    let panel = AppState.shared.appDelegate?.panel
    PreviewToolbarDebug.log(
      "STATE \(action) sel=[\(shortIDs(appState.navigator.selection.items))] "
      + "lead=\(appState.navigator.leadHistoryItem.map { String($0.id.uuidString.prefix(8)) } ?? "nil") "
      + "toolbar=[\(shortIDs(toolbarItems))] editEnabled=\(editItemEnabled) "
      + "key=\(panel?.isKeyWindow ?? false) movable=\(panel?.isMovableByWindowBackground ?? false)"
    )
  }

  var body: some View {
    HStack {
      if !toolbarItems.isEmpty {
        Spacer()

        if selectedImageItem != nil {
          ToolbarButton {
            guard let selectedImageText else { return }
            Clipboard.shared.copyInMaccy(selectedImageText)
          } label: {
            Image(systemName: "text.viewfinder")
          }
          .shortcutKeyHelp(key: "CopyExtractedText", tableName: "PreviewItemView")
          .disabled(selectedImageText == nil)
        }

        ToolbarButton {
          logToolbarState("pin")
          let ids = toolbarItems.map(\.id.uuidString).joined(separator: ",")
          PreviewToolbarDebug.log("CALLBACK pin ids=[\(ids)]")
          withAnimation {
            appState.togglePin()
          }
          let nowPinned = toolbarItems.map { $0.isPinned ? "1" : "0" }.joined(separator: ",")
          PreviewToolbarDebug.log("DATA pin done isPinned=[\(nowPinned)]")
        } label: {
          if (toolbarItems.allSatisfy { $0.isPinned }) {
            Image(systemName: "pin.slash.fill")
          } else {
            Image(systemName: "pin")
          }
        }
        .shortcutKeyHelp(
          name: .pin,
          key: shouldUnpin ? "UnpinKey" : "PinKey",
          tableName: "PreviewItemView",
          replacementKey: "pinKey"
        )
        .disabled(pinActionDisabled)

        ToolbarButton {
          logToolbarState("edit")
          let id = editableItem?.id.uuidString ?? "nil"
          PreviewToolbarDebug.log("CALLBACK edit id=\(id) enabled=\(editItemEnabled)")
          // Store only the stable ID in the shared AppState. A local @State here
          // would be discarded as soon as the nested preview hosting view
          // rebuilds its rootView, so the sheet would never appear.
          appState.editingItemID = editableItem?.id
          appState.isEditingItem = appState.editingItemID != nil
          PreviewToolbarDebug.log("DATA edit sheet present=\(appState.editingItemID != nil)")
        } label: {
          Image(systemName: "pencil.and.list.clipboard")
        }
        .shortcutKeyHelp(key: "EditItem", tableName: "PreviewItemView")
        .disabled(!editItemEnabled)
        .accessibilityIdentifier("edit-item")

        ToolbarButton {
          logToolbarState("delete")
          let ids = toolbarItems.map(\.id.uuidString).joined(separator: ",")
          PreviewToolbarDebug.log("CALLBACK delete ids=[\(ids)]")
          appState.deleteSelection()
          PreviewToolbarDebug.log("DATA delete done remainingLead=\(appState.navigator.leadHistoryItem?.id.uuidString ?? "nil")")
        } label: {
          Image(systemName: "trash")
        }
        .shortcutKeyHelp(
          name: .delete,
          key: "DeleteKey",
          tableName: "PreviewItemView",
          replacementKey: "deleteKey"
        )
      }

      if appState.navigator.pasteStackSelected {
        ToolbarButton {
          appState.removePasteStack()
        } label: {
          Image(systemName: "stop")
        }
        .accessibilityLabel(Text("toolbar_remove_paste_stack_action"))
      }
    }
    .sheet(item: editingItemBinding) { item in
      ItemEditorView(for: item)
    }
  }
}
