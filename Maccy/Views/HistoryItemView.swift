import Defaults
import SwiftUI

struct HistoryItemView: View {
  @Bindable var item: HistoryItemDecorator
  var previous: HistoryItemDecorator?
  var next: HistoryItemDecorator?
  var index: Int

  private var selectionAppearance: SelectionAppearance {
    let previousSelected = previous?.isSelected ?? false
    let nextSelected = next?.isSelected ?? false
    switch (previousSelected, nextSelected) {
    case (true, false):
      return .topConnection
    case (false, true):
      return .bottomConnection
    case (true, true):
      return .topBottomConnection
    default:
      return .none
    }
  }

  @Default(.showHexColorSwatch) private var showHexColorSwatch
  @Environment(AppState.self) private var appState

  private var colorSwatchImage: NSImage? {
    guard showHexColorSwatch else { return nil }
    return ColorImage.from(item.title)
  }

  private func performSelect() {
    let debugLine = "\(Date()) performSelect flags=\(NSEvent.modifierFlags.rawValue) current=\(NSApp.currentEvent?.modifierFlags.rawValue ?? 0) clickCount=\(NSApp.currentEvent?.clickCount ?? 0)\n"
    if let handle = FileHandle(forWritingAtPath: "/tmp/maccy-click-debug.log") {
      handle.seekToEndOfFile()
      handle.write(Data(debugLine.utf8))
      handle.closeFile()
    } else {
      try? debugLine.write(toFile: "/tmp/maccy-click-debug.log", atomically: true, encoding: .utf8)
    }
    // System double-click recognition. No custom timer or extra delay is used.
    if (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
      appState.pasteItemOnDoubleClick(item)
      return
    }

    // Read live modifier state. NSApp.currentEvent can still be the summon
    // shortcut when a synthetic (or very fast real) click arrives, which would
    // wrongly turn an ordinary click into a modifier copy/paste.
    let flags = NSEvent.modifierFlags
      .intersection(.deviceIndependentFlagsMask)
      .subtracting([.capsLock, .numericPad, .function])

    if flags.contains(.command) && appState.multiSelectionEnabled {
      appState.navigator.addToSelection(item: item)
    } else if flags.isEmpty {
      // A plain click only selects. Copying/pasting must wait for the system
      // double-click on this same row, otherwise the panel closes before the
      // second click can arrive.
      appState.navigator.selectWithoutScrolling(id: item.id)
    } else {
      // Modifier-click keeps the original copy/paste shortcuts.
      Task {
        appState.history.select(item, flags: flags)
      }
    }
  }

  var body: some View {
    ListItemView(
      id: item.id,
      selectionId: item.id,
      appIcon: item.applicationImage,
      image: item.thumbnailImage,
      accessoryImage: item.thumbnailImage != nil ? nil : colorSwatchImage,
      attributedTitle: item.attributedTitle,
      shortcuts: item.shortcuts,
      isSelected: item.isSelected,
      selectionIndex: item.multiSelectionIndex,
      selectionAppearance: selectionAppearance,
      accessibilityLabel: item.accessibilityLabel
    ) {
      Text(verbatim: item.title)
    }
    .accessibilityIdentifier("copy-history-item")
    .buttonAction(performSelect)
    .onAppear {
      item.ensureThumbnailImage()
    }
    .accessibilityAction(named: Text(item.isPinned ? "history_item_unpin_action" : "history_item_pin_action")) {
      appState.history.togglePin(item)
    }
    .accessibilityAction(named: Text("history_item_delete_action")) {
      appState.history.delete(item)
    }
  }
}
