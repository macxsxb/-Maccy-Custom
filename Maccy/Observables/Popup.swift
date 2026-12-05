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
  static let minimumPreviewHeight: CGFloat = 150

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

  // Keep image rows the same height as text rows so the record list stays
  // as compact as upstream Maccy.
  static let thumbnailBoxHeight: CGFloat = itemHeight - 10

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
  private var lastClickTime: TimeInterval = 0
  private var lastClickLocation: NSPoint = .zero

  // Global monitor for the "double Option" summon shortcut. It must be global
  // because Maccy is not active when the gesture happens.
  private var optionMonitor: Any?
  private var lastOptionDownTime: TimeInterval = 0
  // macOS virtual keycodes: 58 = left Option (kVK_Option), 61 = right Option.
  // Only the left Option summons Maccy; the right one is intentionally ignored.
  private static let optionKeyCodes: Set<Int64> = [58]
  private static let doubleOptionInterval: TimeInterval = 0.6

  private var state: PopupState = .toggle

  init() {
    KeyboardShortcuts.onKeyDown(for: .popup, action: handleFirstKeyDown)
    initEventsMonitor()
    initOptionMonitor()
  }

  isolated deinit {
      deinitEventsMonitor()
      deinitOptionMonitor()
  }

  func initEventsMonitor() {
    guard eventsMonitor == nil else { return }

    self.eventsMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.flagsChanged, .keyDown, .leftMouseUp],
      handler: handleEvent
    )
  }

  func deinitEventsMonitor() {
    guard let eventsMonitor else { return }

    NSEvent.removeMonitor(eventsMonitor)
  }

  func initOptionMonitor() {
    guard optionMonitor == nil else { return }

    // flagsChanged is used instead of keyDown because Option is a modifier key.
    // A global monitor is required so the gesture works while another app is active.
    optionMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) { [weak self] event in
      self?.handleOptionFlagsChanged(event)
    }
  }

  func deinitOptionMonitor() {
    guard let optionMonitor else { return }

    NSEvent.removeMonitor(optionMonitor)
    self.optionMonitor = nil
  }

  /// Global monitor entry point. When the panel is open it is the key window,
  /// so follow-up Option events become local instead; see handleFlagsChanged.
  private func handleOptionFlagsChanged(_ event: NSEvent) {
    _ = recordDoubleOptionPress(event)
  }

  /// Shared double-tap detector used by both the global monitor and the
  /// local event monitor. The first double-press opens the panel, the next
  /// one closes it. Only a bare left Option press counts.
  @discardableResult
  private func recordDoubleOptionPress(_ event: NSEvent) -> Bool {
    guard Defaults[.doubleOptionToOpen] else { return false }
    guard Self.optionKeyCodes.contains(Int64(event.keyCode)) else { return false }

    // Only react when Option is being pressed down, not when it is released.
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.contains(.option) else { return false }
    // Caps Lock is deliberately not treated as an "other" modifier: many
    // users keep it on (or use it to switch input methods), and rejecting it
    // made the double-Option gesture silently fail. ⌥⇧/⌥⌘/⌥⌃ stay excluded.
    let hasOtherModifiers = flags.contains(.command) ||
      flags.contains(.control) ||
      flags.contains(.shift)
    guard !hasOtherModifiers else {
      lastOptionDownTime = 0
      return false
    }

    let now = event.timestamp
    if now - lastOptionDownTime <= Self.doubleOptionInterval {
      lastOptionDownTime = 0
      DispatchQueue.main.async { [weak self] in
        self?.toggleByDoubleOption()
      }
      return true
    }

    lastOptionDownTime = now
    return false
  }

  private func toggleByDoubleOption() {
    guard Defaults[.doubleOptionToOpen] else { return }
    guard !AppState.shared.isEditingItem else { return }

    if isClosed() {
      open(height: height)
    } else {
      close()
    }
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
    // If the preview is non-empty make sure the window accomodates for it to be visible.
    if AppState.shared.preview.state.isOpen && AppState.shared.navigator.leadSelection != nil {
      minHeight = max(minHeight, Self.minimumPreviewHeight)
    }
    minHeight = max(headerHeight + Self.verticalPadding, minHeight)

    height = max(height, minHeight)
    height = min(height, Defaults[.windowSize].height)
    return height
  }

  private func suitableHeight(for historyListHeight: CGFloat) -> CGFloat {
    return historyListHeight + headerHeight + extraTopHeight + extraBottomHeight + footerHeight
  }

  func resize(height: CGFloat) {
    // The fixed split window is sized only by the user. Updating this cached
    // height keeps other upstream logic consistent without moving the panel.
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
    case .leftMouseUp:
      return handleMouseUp(event)
    default:
      return event
    }
  }

  /// Detects double clicks at the AppKit level. SwiftUI tap gestures are
  /// rebuilt when the first click changes selection, so they cannot reliably
  /// recognize the second click of a system double click.
  private func handleMouseUp(_ event: NSEvent) -> NSEvent? {
    guard Defaults[.doubleClickToPaste],
          let panel = AppState.shared.appDelegate?.panel,
          panel.isPresented,
          event.window === panel else {
      return event
    }

    // Ignore clicks in the fixed preview pane. Only records in the list paste.
    let split = AppState.shared.split
    let previewWidth = split.previewWidth(for: panel.frame.width)
    let topInset = AppState.shared.popup.headerHeight + 8
    let bottomInset = AppState.shared.popup.footerHeight + 16
    guard event.locationInWindow.x >= previewWidth + 4,
          event.locationInWindow.y <= panel.frame.height - topInset,
          event.locationInWindow.y >= bottomInset else { return event }

    let now = event.timestamp
    let location = event.locationInWindow
    let isDoubleClick = now - lastClickTime <= 0.4 &&
      abs(location.x - lastClickLocation.x) <= 6 &&
      abs(location.y - lastClickLocation.y) <= 6
    lastClickTime = now
    lastClickLocation = location
    guard isDoubleClick else { return event }
    lastClickTime = 0

    Task { @MainActor in
      let state = AppState.shared
      // Lock the record by stable identifier before any list update can run.
      guard let current = state.navigator.leadHistoryItem else { return }
      let lockedID = current.id
      guard Accessibility.requireAccessibilityPermission() else { return }

      state.popup.close()
      Clipboard.shared.restoreFocus()
      guard let locked = state.history.items.first(where: { $0.id == lockedID }) else { return }
      Clipboard.shared.copy(locked.item, removeFormatting: Defaults[.removeFormattingByDefault])
      try? await Task.sleep(for: .milliseconds(30))
      Clipboard.shared.paste()
      state.history.searchQuery = ""
    }

    // Consume the second mouse-up so it doesn't issue a redundant selection.
    return nil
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
    // Once the panel is key, Option events arrive here instead of the global
    // monitor. Handle the same double-tap gesture so it can also close us.
    if state == .toggle, recordDoubleOptionPress(event) {
      return event
    }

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
