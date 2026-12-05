import AppKit
import Defaults
import Observation
import SwiftUI

/// Controls the small floating preview panel that replaced the fixed left
/// column. The panel follows the cursor while the pointer is over the history
/// list, stops following once the pointer is inside the preview (so toolbar
/// buttons and the metadata footer are easy to use), and sizes itself to the
/// selected record without ever resizing the main list window.
@MainActor
@Observable
final class FloatingPreviewController {
  /// Whether the panel currently tracks the mouse. Set to false while the
  /// pointer is inside the panel so it can be operated without running away.
  private(set) var isFollowingCursor = true

  /// The last resolved size, also used to place the panel on screen.
  private(set) var panelSize: NSSize = NSSize(
    width: Popup.floatingPreviewMinWidth,
    height: Popup.floatingPreviewMinHeight
  )

  /// True while the user's pointer is inside the preview panel.
  private(set) var isPointerInside = false

  private var globalMouseMonitor: Any?
  private var localMouseMonitor: Any?
  private var monitoring = false
  /// Coalesces high-frequency mouse events into at most one pending update.
  private var mouseUpdatePending = false

  /// The panel is created once by AppDelegate and retained here. It must be a
  /// strong reference: the creator does not keep a separate strong reference.
  var panel: FloatingPreviewPanel?

  // MARK: - Lifecycle

  /// Shows the floating preview and starts cursor tracking. The panel itself
  /// is created once in AppDelegate and reused for every presentation.
  func present() {
    guard let panel else { return }
    updateSize(for: AppState.shared.toolbarItems.first)
    panel.present()
    layoutAfterShow(panel: panel)
    startMonitoring()
  }

  func dismiss() {
    stopMonitoring()
    panel?.close()
  }

  func startMonitoring() {
    guard !monitoring else { return }
    monitoring = true
    isFollowingCursor = true
    isPointerInside = false

    // Global monitor sees the pointer over other apps (Maccy is nonactivating).
    globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) {
      [weak self] _ in
      self?.scheduleMouseUpdate()
    }
    // Local monitor covers movement over the main list panel.
    localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) {
      [weak self] event in
      self?.scheduleMouseUpdate()
      return event
    }
  }

  func stopMonitoring() {
    if let globalMouseMonitor {
      NSEvent.removeMonitor(globalMouseMonitor)
      self.globalMouseMonitor = nil
    }
    if let localMouseMonitor {
      NSEvent.removeMonitor(localMouseMonitor)
      self.localMouseMonitor = nil
    }
    monitoring = false
    isFollowingCursor = true
    isPointerInside = false
  }

  // MARK: - Following

  /// Called from event monitors on arbitrary threads. Coalesces bursts of
  /// mouse-move events so we never build a backlog of MainActor tasks.
  nonisolated private func scheduleMouseUpdate() {
    Task { @MainActor [weak self] in
      guard let self else { return }
      guard !self.mouseUpdatePending else { return }
      self.mouseUpdatePending = true
      // Defer one turn so all events delivered in this run loop tick collapse.
      await Task.yield()
      self.mouseUpdatePending = false
      self.mouseDidMove()
    }
  }

  private func mouseDidMove() {
    guard let panel, panel.isVisible else { return }
    let location = NSEvent.mouseLocation
    let inside = NSMouseInRect(location, panel.frame, false)

    if inside != isPointerInside {
      isPointerInside = inside
      // Freeze the panel while the pointer operates the preview; resume
      // following as soon as the pointer leaves it.
      isFollowingCursor = !inside
    }

    if isFollowingCursor {
      positionPanel(near: location, panel: panel)
    }
  }

  /// Places the panel next to the cursor, biased to the right and vertically
  /// centered, then clamps it inside the screen that owns the cursor.
  private func positionPanel(near cursor: NSPoint, panel: FloatingPreviewPanel) {
    let screen = NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) }
      ?? NSScreen.forPopup
      ?? NSScreen.main
    guard let visible = screen?.visibleFrame else { return }

    let size = panelSize
    let gap = Popup.floatingPreviewCursorOffset

    var x = cursor.x + gap
    if x + size.width > visible.maxX {
      x = cursor.x - gap - size.width
    }
    x = min(max(x, visible.minX), max(visible.minX, visible.maxX - size.width))

    var y = cursor.y - size.height / 2
    y = min(max(y, visible.minY), max(visible.minY, visible.maxY - size.height))

    panel.setFrame(
      NSRect(origin: NSPoint(x: x, y: y), size: size),
      display: false
    )
  }

  /// Recomputes and applies the panel size for the given record. The size is
  /// content-driven but bounded, so switching records never changes the main
  /// list window or its position.
  func updateSize(for item: HistoryItemDecorator?) {
    var newSize = Self.desiredSize(for: item)
    newSize.width = min(max(newSize.width, Popup.floatingPreviewMinWidth), Popup.floatingPreviewMaxWidth)
    newSize.height = min(max(newSize.height, Popup.floatingPreviewMinHeight), Popup.floatingPreviewMaxHeight)
    panelSize = newSize
    panel?.setContentSize(newSize)

    if let panel, panel.isVisible, isFollowingCursor {
      positionPanel(near: NSEvent.mouseLocation, panel: panel)
    }
  }

  /// Immediately re-position after first showing the panel.
  func layoutAfterShow(panel: FloatingPreviewPanel) {
    positionPanel(near: NSEvent.mouseLocation, panel: panel)
  }

  // MARK: - Content-driven sizing

  static func desiredSize(for item: HistoryItemDecorator?) -> NSSize {
    let chrome = Popup.floatingPreviewToolbarHeight
      + Popup.floatingPreviewInfoHeight
      + Popup.verticalPadding * 2
      + 10

    if let item, item.hasImage {
      // Use the already-decoded thumbnail/preview aspect ratio when available.
      // Fall back to 4:3 before an image finishes decoding.
      let ratio: CGFloat
      if let image = item.previewImage ?? item.thumbnailImage, image.size.height > 0 {
        ratio = image.size.width / image.size.height
      } else {
        ratio = 4.0 / 3.0
      }
      let bodyMax = Popup.floatingPreviewMaxHeight - chrome
      let bodyMin = Popup.floatingPreviewMinHeight - chrome
      var w = min(Popup.floatingPreviewMaxWidth, max(Popup.floatingPreviewMinWidth, bodyMax * ratio))
      var h = w / ratio
      if h > bodyMax {
        h = bodyMax
        w = h * ratio
      }
      if h < bodyMin {
        h = bodyMin
        w = h * ratio
      }
      return NSSize(width: w.rounded(), height: (h + chrome).rounded())
    }

    let length = item?.previewText.string.count ?? 0
    if length <= 80 {
      return NSSize(
        width: Popup.floatingPreviewMinWidth,
        height: Popup.floatingPreviewMinHeight
      )
    } else if length <= 400 {
      return NSSize(
        width: 340,
        height: (Popup.floatingPreviewMinHeight + Popup.floatingPreviewMaxHeight / 2).rounded()
      )
    }
    return NSSize(
      width: Popup.floatingPreviewMaxWidth,
      height: Popup.floatingPreviewMaxHeight
    )
  }
}
