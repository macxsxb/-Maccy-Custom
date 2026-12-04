import AppKit
import Defaults
import KeyboardShortcuts
import OSLog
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
  private let doubleClickLogger = Logger(subsystem: "org.p0deje.Maccy", category: "double-click")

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
      matching: [.flagsChanged, .keyDown, .leftMouseUp],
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
    lastClickTime = 0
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
    self.height = suitableHeight(for: height)
    AppState.shared.appDelegate?.panel.verticallyResize(to: preferredHeight(for: self.height))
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

  /// Double-click paste is detected here instead of with a SwiftUI TapGesture.
  /// A single click changes the list selection, which recreates the SwiftUI
  /// gesture recognizer and prevents the second tap from being recognized as
  /// a double tap. An AppKit event monitor is installed once and is stable.
  private func handleMouseUp(_ event: NSEvent) -> NSEvent? {
    guard Defaults[.doubleClickToPaste],
          let panel = AppState.shared.appDelegate?.panel,
          panel.isPresented else {
      return event
    }

    // Use screen coordinates for every geometric check. The panel resizes when
    // the preview opens on single click, so window coordinates of the same
    // physical point shift between the two clicks of a double click.
    let windowPoint = event.locationInWindow
    let screenPoint: NSPoint
    if let eventWindow = event.window {
      screenPoint = NSPoint(
        x: eventWindow.frame.origin.x + windowPoint.x,
        y: eventWindow.frame.origin.y + windowPoint.y
      )
    } else {
      screenPoint = NSEvent.mouseLocation
    }

    // Ignore clicks outside the panel.
    guard panel.frame.contains(screenPoint) else {
      lastClickTime = 0
      return event
    }

    // Keep the search field's native double-click (word selection). The panel
    // holds focus in the search field the whole time, so checking only the
    // firstResponder's *type* would wrongly skip every list-item click. Check
    // whether the click actually lands inside the focused text view instead.
    if let responder = panel.firstResponder as? NSView {
      let responderFrame = responder.convert(responder.bounds, to: nil)
      if responderFrame.contains(windowPoint) {
        lastClickTime = 0
        return event
      }
    }

    let now = event.timestamp
    let isDoubleClick = event.clickCount >= 2 ||
      (now - lastClickTime <= 0.5 &&
        hypot(screenPoint.x - lastClickLocation.x, screenPoint.y - lastClickLocation.y) <= 10)
    lastClickTime = now
    lastClickLocation = screenPoint
    doubleClickLogger.info(
      "mouseUp clickCount=\(event.clickCount) double=\(isDoubleClick) point=\(screenPoint.x, privacy: .public),\(screenPoint.y, privacy: .public)"
    )

    guard isDoubleClick else { return event }

    // The first click already selected and copied the record, so paste it.
    Task { @MainActor in
      let state = AppState.shared
      guard let item = state.navigator.leadHistoryItem else { return }
      state.popup.close()
      Clipboard.shared.copy(item.item, removeFormatting: Defaults[.removeFormattingByDefault])
      Clipboard.shared.paste()
      state.history.searchQuery = ""
      self.doubleClickLogger.info("paste dispatched")
    }

    // Consume the second mouse-up so it doesn't issue a redundant copy.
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
