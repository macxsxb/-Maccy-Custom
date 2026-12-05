import AppKit
import Defaults
import Foundation
import Observation

/// Geometry for the always-visible two-column layout. Width and ratio are
/// stored independently so restoring a window never changes the preview ratio.
@Observable
final class SplitViewController {
  static let minimumPreviewWidth: CGFloat = 260
  static let minimumListWidth: CGFloat = 300
  static let defaultWindowWidth: CGFloat = 920
  static let defaultPreviewRatio: CGFloat = 0.42
  static let minimumWindowHeight: CGFloat = 360
  static let dividerWidth: CGFloat = 8
  // Give the record list ~5% more room than the raw ratio would allocate.
  // Preview stays fully draggable; the ratio is stored in the inverse space.
  static let listWidthFactor: CGFloat = 1.05

  var previewRatio: CGFloat {
    didSet {
      let clamped = min(max(previewRatio, 0.15), 0.8)
      if clamped != previewRatio { previewRatio = clamped }
      Defaults[.splitPreviewRatio] = previewRatio
    }
  }

  var windowSize: NSSize {
    didSet {
      let width = max(windowSize.width, Self.minimumPreviewWidth + Self.minimumListWidth)
      let height = max(windowSize.height, Self.minimumWindowHeight)
      let clamped = NSSize(width: width, height: height)
      if clamped != windowSize { windowSize = clamped }
      Defaults[.windowSize] = windowSize
    }
  }

  init() {
    let saved = Defaults[.windowSize]
    windowSize = NSSize(
      width: max(saved.width, Self.minimumPreviewWidth + Self.minimumListWidth),
      height: max(saved.height, Self.minimumWindowHeight)
    )
    previewRatio = min(max(Defaults[.splitPreviewRatio], 0.15), 0.8)
  }

  func previewWidth(for totalWidth: CGFloat) -> CGFloat {
    let basePreview = min(
      max(totalWidth * previewRatio, Self.minimumPreviewWidth),
      totalWidth - Self.minimumListWidth
    )
    let baseList = totalWidth - basePreview - Self.dividerWidth
    let widenedList = baseList * Self.listWidthFactor
    let preview = totalWidth - Self.dividerWidth - widenedList
    return min(max(preview, Self.minimumPreviewWidth), totalWidth - Self.minimumListWidth)
  }

  func setPreviewWidth(_ width: CGFloat, totalWidth: CGFloat) {
    let maxWidth = max(Self.minimumPreviewWidth, totalWidth - Self.minimumListWidth)
    let clamped = min(max(width, Self.minimumPreviewWidth), maxWidth)
    let widenedList = totalWidth - clamped - Self.dividerWidth
    let baseList = widenedList / Self.listWidthFactor
    let basePreview = totalWidth - Self.dividerWidth - baseList
    previewRatio = min(max(basePreview / totalWidth, 0.15), 0.8)
  }

  /// Places the window so the cursor lands just inside the top of the record
  /// list. The real cursor is never moved; only the window origin changes.
  func originForMouse(in screenFrame: NSRect, windowSize: NSSize, headerHeight: CGFloat) -> NSPoint {
    let mouse = NSEvent.mouseLocation
    let previewWidth = previewWidth(for: windowSize.width)
    let listMinX = windowSize.width - previewWidth
    let targetX = mouse.x - (listMinX + 28)
    let targetY = mouse.y - (windowSize.height - 64 - headerHeight)
    return NSPoint(
      x: min(max(targetX, screenFrame.minX), screenFrame.maxX - windowSize.width),
      y: min(max(targetY, screenFrame.minY), screenFrame.maxY - windowSize.height)
    )
  }
}
