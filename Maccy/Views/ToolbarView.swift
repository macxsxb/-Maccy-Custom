import Defaults
import KeyboardShortcuts
import SwiftUI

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
    Button(action: action) {
      label()
    }
    .buttonStyle(.plain)
    .frame(height: 23)
    .excludeFromWindowMovableByBackground()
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
  @State private var editingItem: HistoryItemDecorator?

  @Namespace var unionNamespace

  enum Section: Hashable {
    case itemOptions
  }

  /// The toolbar acts on the record shown in the fixed preview. Hovering a row
  /// and keyboard navigation both update the navigator selection, so this is
  /// the same stable ID as the list highlight and the preview pane.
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
          withAnimation {
            appState.togglePin()
          }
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
          appState.isEditingItem = true
          editingItem = editableItem
        } label: {
          Image(systemName: "pencil.and.list.clipboard")
        }
        .shortcutKeyHelp(key: "EditItem", tableName: "PreviewItemView")
        .disabled(!editItemEnabled)
        .accessibilityIdentifier("edit-item")

        ToolbarButton {
          appState.deleteSelection()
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
    .sheet(item: $editingItem, onDismiss: {
      finishEditingPinnedItem()
    }) { item in
      ItemEditorView(for: item)
    }
  }

  private func finishEditingPinnedItem() {
    editingItem = nil
    appState.isEditingItem = false
  }
}
