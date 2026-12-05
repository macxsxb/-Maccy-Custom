import AppKit
import ApplicationServices

struct FocusContext: @unchecked Sendable {
  let application: NSRunningApplication?
  let element: AXUIElement?
}

enum Accessibility {
  static func captureFocus() -> FocusContext {
    let application = NSWorkspace.shared.frontmostApplication
    var focused: CFTypeRef?
    let systemWide = AXUIElementCreateSystemWide()
    let status = AXUIElementCopyAttributeValue(
      systemWide,
      kAXFocusedUIElementAttribute as CFString,
      &focused
    )
    let element: AXUIElement? = status == .success ? (focused as? AXUIElement) : nil
    return FocusContext(application: application, element: element)
  }

  static func restoreFocus(_ context: FocusContext) {
    context.application?.activate(options: [.activateIgnoringOtherApps])
    if let element = context.element {
      AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }
  }

  /// Returns true when it is safe to synthesize Command-V. When permission is
  /// missing we explain exactly what must be enabled instead of silently
  /// copying the record and doing nothing else.
  @discardableResult
  static func requireAccessibilityPermission() -> Bool {
    if AXIsProcessTrusted() { return true }

    let options: NSDictionary = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true]
    _ = AXIsProcessTrustedWithOptions(options)

    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = NSLocalizedString("accessibility_alert_message", comment: "")
    alert.informativeText = NSLocalizedString("accessibility_alert_comment", comment: "")
    alert.addButton(withTitle: NSLocalizedString("accessibility_alert_deny", comment: ""))
    alert.addButton(withTitle: NSLocalizedString("accessibility_alert_open", comment: ""))
    if alert.runModal() == .alertSecondButtonReturn,
       let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
      NSWorkspace.shared.open(url)
    }
    return false
  }
}
