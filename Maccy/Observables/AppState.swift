import AppKit
import ApplicationServices
import Defaults
import Foundation
import Settings
import SwiftUI

@Observable
class AppState: Sendable {
  static let shared = AppState(history: History.shared, footer: Footer())

  let multiSelectionEnabled = false

  var appDelegate: AppDelegate?
  var popup: Popup
  var history: History
  var footer: Footer
  var navigator: NavigationManager
  var preview: SlideoutController
  /// Cursor-following floating preview panel that replaced the fixed left
  /// column. Size and placement are owned by this controller.
  var floatingPreview = FloatingPreviewController()

  var isEditingItem: Bool = false
  private var excludedHoverCount = 0

  /// Records the fixed preview and its toolbar operate on. Hovering a row
  /// updates the navigator selection, so this is the same stable record ID as
  /// the list highlight and the preview pane. The fallback keeps the toolbar
  /// bound as soon as the panel opens, before any list click has happened.
  var toolbarItems: [HistoryItemDecorator] {
    let selected = navigator.selection.items
    if !selected.isEmpty { return selected }
    if let lead = navigator.leadHistoryItem { return [lead] }
    return []
  }

  var suppressPopupAutoClose: Bool {
    return navigator.isDragAndDropInProgress || isEditingItem
  }

  var searchVisible: Bool {
    if !Defaults[.showSearch] { return false }
    switch Defaults[.searchVisibility] {
    case .always: return true
    case .duringSearch: return !history.searchQuery.isEmpty
    }
  }

  var menuIconText: String {
    var title = history.firstUnpinnedItem?.text.shortened(to: 100)
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    title.unicodeScalars.removeAll(where: CharacterSet.newlines.contains)
    return title.shortened(to: 20)
  }

  private let about = About()
  private var settingsWindowController: SettingsWindowController?

  init(history: History, footer: Footer) {
    self.history = history
    self.footer = footer
    popup = Popup()
    navigator = NavigationManager(history: history, footer: footer)
    preview = SlideoutController(
      onContentResize: { contentWidth in
        Defaults[.windowSize].width = contentWidth
      },
      onSlideoutResize: { previewWidth in
        Defaults[.previewWidth] = previewWidth
      })
    preview.contentWidth = Defaults[.windowSize].width
    preview.slideoutWidth = Defaults[.previewWidth]
  }

  /// Make sure the fixed pane has something to show when the panel appears.
  /// This only changes selection/preview; it never touches the system clipboard.
  @MainActor
  func ensurePreviewSelection() {
    warmThumbnailCacheIfNeeded()
    guard navigator.selection.isEmpty, navigator.leadHistoryItem == nil else { return }
    guard history.pasteStack == nil else { return }

    if let item = history.firstUnpinnedItem ?? history.firstPinnedItem {
      navigator.select(item: item)
    }
  }

  /// Decode all history thumbnails once in the background so scrolling never
  /// pays image-decode cost as new rows appear. Guaranteed to run at most once
  /// per image (the cache lookup in warmThumbnails dedupes subsequent calls).
  @MainActor
  private func warmThumbnailCacheIfNeeded() {
    let items = Array(history.items)
    guard !items.isEmpty else { return }
    let entries = HistoryItemDecorator.thumbnailWarmupEntries(for: items)
    guard !entries.isEmpty else { return }
    ImageDecodePipeline.warmThumbnails(entries, to: HistoryItemDecorator.thumbnailImageSize)
  }

  @MainActor
  func beginExcludedHover() {
    excludedHoverCount += 1
    appDelegate?.panel.isMovableByWindowBackground = false
  }

  @MainActor
  func endExcludedHover() {
    excludedHoverCount = max(0, excludedHoverCount - 1)
    if excludedHoverCount == 0 {
      appDelegate?.panel.isMovableByWindowBackground = true
    }
  }

  @MainActor
  func resetExcludedHoverCount() {
    excludedHoverCount = 0
  }

  @MainActor
  func select(flags modifierFlags: NSEvent.ModifierFlags) {
    if !navigator.selection.isEmpty {
      if navigator.isMultiSelectInProgress {
        navigator.isManualMultiSelect = false
        history.startPasteStack(selection: &navigator.selection, flags: modifierFlags)
      } else {
        history.select(navigator.selection.first, flags: modifierFlags)
      }
    } else if let item = footer.selectedItem {
      // TODO: Use item.suppressConfirmation, but it's not updated!
      if item.confirmation != nil, Defaults[.suppressClearAlert] == false {
        item.showConfirmation = true
      } else {
        item.action()
      }
    } else {
      Clipboard.shared.copyInMaccy(history.searchQuery)
      history.searchQuery = ""
    }
  }

  /// Double-click paste. The record is frozen into an immutable snapshot at
  /// gesture time, so a list refresh, resort or pointer move cannot change the
  /// content that gets pasted.
  @MainActor
  func pasteItemOnDoubleClick(_ decorator: HistoryItemDecorator) {
    let snapshot = Clipboard.Snapshot(
      id: decorator.id,
      title: decorator.item.title,
      application: decorator.item.application,
      contents: decorator.item.contents.map { ($0.type, $0.value) }
    )

    guard let target = PasteTarget.current else { return }

    Clipboard.shared.copy(
      snapshot: snapshot,
      removeFormatting: Defaults[.removeFormattingByDefault]
    )
    popup.close()

    // Restore the original app and its focused text element before synthesizing ⌘V.
    // If the target cannot be made frontmost, stop instead of pasting into Maccy.
    guard target.restore() else { return }
    Clipboard.shared.paste()
  }

  @MainActor
  func togglePin() {
    let items = toolbarItems
    withTransaction(Transaction()) {
      for item in items {
        history.togglePin(item)
      }
    }
  }

  @MainActor
  func removePasteStack() {
    history.interruptPasteStack()
    ensurePreviewSelection()
  }

  @MainActor
  func deleteSelection() {
    let items = toolbarItems
    guard let leadItem = items.first else { return }
    let nextUnselectedItem = history.nearestVisible(to: leadItem) { !$0.isSelected }

    withTransaction(Transaction()) {
      for item in items {
        history.delete(item)
      }
      navigator.select(item: nextUnselectedItem)
    }
  }

  func openAbout() {
    about.openAbout(nil)
  }

  @MainActor
  func openPreferences() { // swiftlint:disable:this function_body_length
    if settingsWindowController == nil {
      let generalTitle = NSLocalizedString("Title", tableName: "GeneralSettings", comment: "")
      let storageTitle = NSLocalizedString("Title", tableName: "StorageSettings", comment: "")
      let appearanceTitle = NSLocalizedString("Title", tableName: "AppearanceSettings", comment: "")
      let ignoreTitle = NSLocalizedString("Title", tableName: "IgnoreSettings", comment: "")
      let advancedTitle = NSLocalizedString("Title", tableName: "AdvancedSettings", comment: "")
      let toolbarTitles = [generalTitle, storageTitle, appearanceTitle, ignoreTitle, advancedTitle]
      let titleAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
      let titleWidth = toolbarTitles.reduce(CGFloat.zero) {
        $0 + ($1 as NSString).size(withAttributes: titleAttributes).width
      }
      let toolbarItemSpacing: CGFloat = 24
      let toolbarEdgeSpacing: CGFloat = 40
      let toolbarWidth = titleWidth + CGFloat(toolbarTitles.count) * toolbarItemSpacing + toolbarEdgeSpacing
      let minimumWidth = max(500, ceil(toolbarWidth))
      settingsWindowController = SettingsWindowController(
        panes: [
          Settings.Pane(
            identifier: Settings.PaneIdentifier.general,
            title: generalTitle,
            toolbarIcon: NSImage.gearshape!
          ) {
            GeneralSettingsPane()
              .frame(minWidth: minimumWidth)
          },
          Settings.Pane(
            identifier: Settings.PaneIdentifier.storage,
            title: storageTitle,
            toolbarIcon: NSImage.externaldrive!
          ) {
            StorageSettingsPane()
              .frame(minWidth: minimumWidth)
          },
          Settings.Pane(
            identifier: Settings.PaneIdentifier.appearance,
            title: appearanceTitle,
            toolbarIcon: NSImage.paintpalette!
          ) {
            AppearanceSettingsPane()
              .frame(minWidth: minimumWidth)
          },
          Settings.Pane(
            identifier: Settings.PaneIdentifier.ignore,
            title: ignoreTitle,
            toolbarIcon: NSImage.nosign!
          ) {
            IgnoreSettingsPane()
              .frame(minWidth: minimumWidth)
          },
          Settings.Pane(
            identifier: Settings.PaneIdentifier.advanced,
            title: advancedTitle,
            toolbarIcon: NSImage.gearshape2!
          ) {
            AdvancedSettingsPane()
              .frame(minWidth: minimumWidth)
          }
        ]
      )
    }
    settingsWindowController?.show()
    settingsWindowController?.window?.orderFrontRegardless()
  }

  func quit() {
    NSApp.terminate(self)
  }
}
