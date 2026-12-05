import AppKit.NSRunningApplication
import Defaults
import KeyboardShortcuts
import Observation

enum PopupState {
  // Default; shortcut will toggle the popup
  case toggle
  // In this mode, every additional press of the main key
  // will cycle to the next item in the paste history list.
  // Releasing the modifier keys will accept selection and close the popup
  case cycle
  // Transition state when the shortcut is first pressed and
  // we don't know whether we are in "toggle" or "cycle" mode.
  case opening
}

@Observable
class Popup {
  static let verticalSeparatorPadding = 6.0
  static let horizontalSeparatorPadding = 6.0
  static let verticalPadding: CGFloat = 5
  static let horizontalPadding: CGFloat = 5
  // The preview is a permanent left column, not a floating drawer. Keep its
  // width fixed for the lifetime of a presentation, but read it from the
  // layout setting so positioning always follows the actual column width.
  static var previewWidth: CGFloat {
    max(200, Defaults[.fixedPreviewWidth])
  }

  static let dividerWidth: CGFloat = 1

  /// Distance from the window's leading edge to the first item in the list.
  /// The floating-preview layout has a single list column, so the anchor is the
  /// window's own leading inset.
  static var listColumnLeading: CGFloat {
    horizontalPadding
  }

  // MARK: - Floating preview panel
  // The preview is no longer a fixed left column. It is a separate small panel
  // that follows the cursor and locks when the pointer enters it. These bounds
  // keep it compact while still fitting long text and large images.

  /// Comfortable minimum width for the single list column now that the fixed
  /// preview column is gone. Keeps file names and dates readable.
  static let minimumListWidth: CGFloat = 420

  static let floatingPreviewMinWidth: CGFloat = 250
  static let floatingPreviewMaxWidth: CGFloat = 560
  static let floatingPreviewMinHeight: CGFloat = 190
  static let floatingPreviewMaxHeight: CGFloat = 470
  /// Gap between the cursor and the preview panel while following.
  static let floatingPreviewCursorOffset: CGFloat = 26
  static let floatingPreviewToolbarHeight: CGFloat = 33
  static let floatingPreviewInfoHeight: CGFloat = 96

  static let minimumPreviewHeight: CGFloat = 150
  static let dateGroupSpacing: CGFloat = 24

  // Radius used for items inset by the padding. Ensures they visually have the same curvature
  // as the menu.
  static let cornerRadius: CGFloat = if #available(macOS 26.0, *) {
    7
  } else {
    4
  }

  static let itemHeight: CGFloat = if #available(macOS 26.0, *) {
    24
  } else {
    22
  }

  /// Fixed thumbnail box inside a list row. Rows never grow when an image is
  /// decoded: the image is resized to this exact box and the row keeps
  /// `itemHeight`, so date headers and neighbouring rows never shift.
  static let thumbnailBoxHeight: CGFloat = itemHeight - 10
  static let thumbnailBoxWidth: CGFloat = 160

  /// Fixed list-row thumbnail slot. Both the loading placeholder and the
  /// decoded image use this exact box, so a row never changes height when a
  /// thumbnail finishes decoding. The image itself is fitted (never stretched)
  /// inside the box and keeps its original aspect ratio.
  static let thumbnailSlotWidth: CGFloat = 30
  static let thumbnailSlotHeight: CGFloat = itemHeight - 6

  /// Fixed preview decoding limit, matched to the visible preview column
  /// instead of the full screen, so large images decode quickly and cheaply.
  static let previewDecodeMaxHeight: CGFloat = 640

  var needsResize = false
  var height: CGFloat = 0
  var headerHeight: CGFloat = 0
  var extraTopHeight: CGFloat = 0
  var extraBottomHeight: CGFloat = 0
  var footerHeight: CGFloat = 0

  var minimumHeight: CGFloat {
    // Reserve space for 3 items
    return suitableHeight(for: 3 * Popup.itemHeight)
  }

  private var eventsMonitor: Any?

  private var state: PopupState = .toggle

  init() {
    KeyboardShortcuts.onKeyDown(for: .popup, action: handleFirstKeyDown)
    initEventsMonitor()
  }

  isolated deinit {
      deinitEventsMonitor()
  }

  func initEventsMonitor() {
    guard eventsMonitor == nil else { return }

    self.eventsMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.flagsChanged, .keyDown],
      handler: handleEvent
    )
  }

  func deinitEventsMonitor() {
    guard let eventsMonitor else { return }

    NSEvent.removeMonitor(eventsMonitor)
  }

  func open(height: CGFloat, at popupPosition: PopupPosition = Defaults[.popupPosition]) {
    AppState.shared.appDelegate?.panel.open(height: height, at: popupPosition)
  }

  func reset() {
    state = .toggle
    KeyboardShortcuts.enable(.popup)
  }

  func close() {
    AppState.shared.appDelegate?.panel.close()  // close() calls reset
  }

  func isClosed() -> Bool {
    AppState.shared.appDelegate?.panel.isPresented != true
  }

  func preferredHeight(for newHeight: CGFloat) -> CGFloat {
    var height = newHeight

    var minHeight = self.minimumHeight
    minHeight = max(headerHeight + Self.verticalPadding, minHeight)

    height = max(height, minHeight)
    height = min(height, Defaults[.windowSize].height)
    return height
  }

  /// Height used for the one-time frame calculation before the panel is shown.
  /// After that the frame stays put while records are changed.
  func heightForOpening() -> CGFloat {
    let history = AppState.shared.history
    let recordCount = max(4, min(history.items.count, 12))
    let groupCount = max(0, min(history.unpinnedItems.count / 6, 6))
    let estimate = suitableHeight(
      for: CGFloat(recordCount) * Self.itemHeight + CGFloat(groupCount) * 24
    )
    let resolved = max(height, estimate, Self.minimumPreviewHeight)
    return preferredHeight(for: resolved)
  }

  private func suitableHeight(for historyListHeight: CGFloat) -> CGFloat {
    return historyListHeight + headerHeight + extraTopHeight + extraBottomHeight + footerHeight
  }

  func resize(height: CGFloat) {
    // Only remember the measured content height. The panel frame is fixed for
    // the lifetime of each presentation, so changes to the list never move it.
    self.height = suitableHeight(for: height)
    needsResize = false
  }

  private func handleFirstKeyDown() {
    guard !AppState.shared.isEditingItem else { return }

    if isClosed() {
      open(height: height)
      state = .opening
      KeyboardShortcuts.disable(.popup)  // Handle events via eventsMonitor. Re-enable on popup close
      return
    }

    // Maccy was not opened via shortcut. We assume toggle mode and close it
    close()
  }

  private func handleEvent(_ event: NSEvent) -> NSEvent? {
    guard !AppState.shared.isEditingItem else { return event }

    switch event.type {
    case .keyDown:
      return handleKeyDown(event)
    case .flagsChanged:
      return handleFlagsChanged(event)
    default:
      return event
    }
  }

  private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
    if isHotKeyCode(Int(event.keyCode)) {
      if let item = History.shared.pressedShortcutItem {
        AppState.shared.navigator.select(item: item)
        let modifierFlags = NSEvent.ModifierFlags.currentModifierFlags
        Task { @MainActor in
          AppState.shared.history.select(item, flags: modifierFlags)
        }
        return nil
      }

      if state == .opening {
        state = .cycle
        // Next 'if' will highlight next item and then return nil
      }

      if state == .cycle {
        AppState.shared.navigator.highlightNext(allowCycle: true)
        return nil
      }

      if state == .toggle && isHotKeyModifiers(event.modifierFlags) {
        close()
        return nil
      }
    }

    return event
  }

  private func handleFlagsChanged(_ event: NSEvent) -> NSEvent? {
    // If we are in cycle mode, releasing modifiers triggers a selection
    if state == .cycle && allModifiersReleased(event) {
      let modifierFlags = NSEvent.ModifierFlags.currentModifierFlags
      DispatchQueue.main.async {
        AppState.shared.select(flags: modifierFlags)
      }
      return nil
    }

    // Otherwise if in opening mode, enter toggle mode
    if state == .opening && allModifiersReleased(event) {
      state = .toggle
      return event
    }

    return event
  }

  private func isHotKeyCode(_ keyCode: Int) -> Bool {
    guard let shortcut = KeyboardShortcuts.Name.popup.shortcut else {
      return false
    }

    return shortcut.key?.rawValue == keyCode
  }

  private func isHotKeyModifiers(_ modifiers: NSEvent.ModifierFlags) -> Bool {
    guard let shortcut = KeyboardShortcuts.Name.popup.shortcut else {
      return false
    }

    return modifiers.intersection(.deviceIndependentFlagsMask) ==
      shortcut.modifiers.intersection(.deviceIndependentFlagsMask)
  }

  private func allModifiersReleased(_ event: NSEvent) -> Bool {
    return event.modifierFlags.isDisjoint(with: .deviceIndependentFlagsMask)
  }
}
