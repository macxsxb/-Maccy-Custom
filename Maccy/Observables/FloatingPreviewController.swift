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

    // Never exceed the visible screen: on small displays shrink the panel to
    // fit rather than letting it spill off the edge.
    if let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
         ?? NSScreen.forPopup ?? NSScreen.main,
       let visible = screen?.visibleFrame {
      newSize.width = min(newSize.width, visible.width)
      newSize.height = min(newSize.height, visible.height)
    }

    guard newSize != panelSize else { return }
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
    // Vertical space consumed by the fixed toolbar, the four-row metadata
    // footer, and padding. The image body gets only what remains.
    let chrome = Popup.floatingPreviewToolbarHeight
      + Popup.floatingPreviewInfoHeight
      + Popup.verticalPadding * 2
      + 10

    if let item, item.hasImage {
      // Neutral ratio while decoding. Once the real bitmap lands,
      // `imageAspectRatio` reflects its true (EXIF-aware) dimensions and the
      // view triggers a single re-layout. No previous item's ratio is reused.
      let ratio = item.imageAspectRatio ?? 4.0 / 3.0

      // Available body area = window bounds minus toolbar/footer/padding.
      let bodyMaxW = Popup.floatingPreviewMaxWidth - 20
      let bodyMaxH = Popup.floatingPreviewMaxHeight - chrome
      let bodyMinH = max(60, Popup.floatingPreviewMinHeight - chrome)

      // ONE scale for both axes: size the body to the image's ratio, then
      // shrink uniformly to fit the available box. Never stretch the short
      // side to fill the window; letterbox instead.
      let fitScale = min(bodyMaxW / ratio, bodyMaxH)
      var bodyH = min(bodyMaxH, max(bodyMinH, fitScale))
      var bodyW = ratio * bodyH
      if bodyW > bodyMaxW {
        // Ultra-wide: keep the ratio, let the body get shorter than bodyMinH.
        bodyW = bodyMaxW
        bodyH = bodyW / ratio
      }

      return NSSize(width: (bodyW + 20).rounded(), height: (bodyH + chrome).rounded())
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
