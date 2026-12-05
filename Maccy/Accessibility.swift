import AppKit

struct Accessibility {
  private static var allowed: Bool {
    AXIsProcessTrustedWithOptions(nil)
  }

  /// Posts the ⌘V keypress needed by paste actions. Returns false when the
  /// process is not trusted, after presenting an explicit explanation.
  @discardableResult
  static func check() -> Bool {
    guard !allowed else {
      return true
    }

    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = NSLocalizedString("accessibility_required_title", comment: "")
    alert.informativeText = NSLocalizedString("accessibility_required_message", comment: "")
    alert.addButton(withTitle: NSLocalizedString("accessibility_required_ok", comment: ""))
    alert.runModal()
    return false
  }
}
