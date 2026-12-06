import AppKit
import Defaults
import Foundation
import ImageIO
import Observation
import Sauce

/// Shared decoded-thumbnail cache. Rows are recreated lazily while scrolling;
/// keeping decoded images here means revisiting a row never re-reads or
/// re-decodes its source data. Keys include the item identity, target size and
/// screen scale, so a size change naturally misses without manual invalidation.
private final class ThumbnailImageCache {
  static let shared = ThumbnailImageCache()

  private let storage = NSCache<NSString, NSImage>()

  init() {
    storage.countLimit = 600
    storage.totalCostLimit = 160 * 1024 * 1024
  }

  func image(for key: String) -> NSImage? {
    storage.object(forKey: key as NSString)
  }

  func store(_ image: NSImage, for key: String) {
    let cost = max(1, Int(image.size.width * image.size.height * 4))
    storage.setObject(image, forKey: key as NSString, cost: cost)
  }
}

/// Fast scrolling can make dozens of rows appear at once. Capping concurrent
/// decodes keeps the main thread responsive instead of saturating every core
/// with image work. No delay is added to any single decode.
private actor DecodeConcurrencyGate {
  static let shared = DecodeConcurrencyGate()

  private let limit = 3
  private var active = 0
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func acquire() async {
    if active < limit {
      active += 1
      return
    }
    await withCheckedContinuation { continuation in
      waiters.append(continuation)
    }
  }

  func release() {
    if waiters.isEmpty {
      active -= 1
    } else {
      waiters.removeFirst().resume()
    }
  }
}

@Observable
class HistoryItemDecorator: Identifiable, Hashable, HasVisibility {
  private static let previewMaxParagraphSize = 10_000
  private static let thumbnailCacheVersion = 3
  private static let previewCacheVersion = 2
  private static let previewTargetBucket: CGFloat = 16

  static func == (lhs: HistoryItemDecorator, rhs: HistoryItemDecorator) -> Bool {
    return lhs.id == rhs.id
  }

  static var previewImageSize: NSSize { NSScreen.forPopup?.visibleFrame.size ?? NSSize(width: 2048, height: 1536) }
  // Match upstream Maccy: fit inside 340pt x the user's imageMaxHeight,
  // preserving the source aspect ratio and never scaling small images up.
  static var thumbnailImageSize: NSSize {
    NSSize(width: 340, height: CGFloat(Defaults[.imageMaxHeight]))
  }

  static var imageScale: CGFloat {
    max(1, NSScreen.forPopup?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
  }

  static func normalizedPreviewTarget(_ size: CGSize) -> NSSize {
    let bucket = previewTargetBucket
    return NSSize(
      width: max(bucket, (size.width / bucket).rounded() * bucket),
      height: max(bucket, (size.height / bucket).rounded() * bucket)
    )
  }

  private static func cacheKey(version: Int, size: NSSize, scale: CGFloat) -> String {
    "v\(version)-\(Int(size.width))x\(Int(size.height))@\(Int((scale * 100).rounded()))"
  }

  let id = UUID()

  var title: String = ""
  var attributedTitle: AttributedString?

  var isVisible: Bool = true
  var selectionIndex: Int = -1
  var isSelected: Bool {
    return selectionIndex != -1
  }
  var shortcuts: [KeyShortcut] = []

  var application: String? {
    if item.universalClipboard {
      return "iCloud"
    }

    guard let bundle = item.application,
      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
    else {
      return nil
    }

    return url.deletingPathExtension().lastPathComponent
  }

  var hasImage: Bool { item.image != nil || item.localImageFileURL != nil }
  var hasFileURLs: Bool { !item.fileURLs.isEmpty }
  var hasPlainText: Bool { item.text != nil }
  var hasRichText: Bool { item.rtf != nil || item.html != nil }

  var imageFileName: String {
    item.imageFileName ?? NSLocalizedString("image_name_placeholder", comment: "")
  }

  var previewImageGenerationTask: Task<(), Error>?
  private var previewDecodeGeneration = 0
  private var previewCacheKey = ""
  var thumbnailImageGenerationTask: Task<(), Error>?
  private var thumbnailDecodeGeneration = 0
  private var thumbnailCacheKey = ""
  var previewImage: NSImage?
  private(set) var previewText = SizedString("")
  var thumbnailImage: NSImage?
  var applicationImage: ApplicationImage

  @ObservationIgnored
  private(set) lazy var imageSize: String? = {
    if let data = item.imageData {
      return ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }
    if let url = item.localImageFileURL,
       let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
       let size = attributes[.size] as? NSNumber {
      return ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)
    }
    return nil
  }()

  // 10k characters seems to be more than enough on large displays
  var text: String { previewText.string.shortened(to: 10_000) }

  var isPinned: Bool { item.pin != nil }
  var isUnpinned: Bool { item.pin == nil }

  func hash(into hasher: inout Hasher) {
    // We need to hash title and attributedTitle, so SwiftUI knows it needs to update the view if they chage
    hasher.combine(id)
    hasher.combine(title)
    hasher.combine(attributedTitle)
  }

  private(set) var item: HistoryItem

  var multiSelectionIndex: Int? {
    guard selectionIndex >= 0, AppState.shared.navigator.isMultiSelectInProgress else {
      return nil
    }
    return selectionIndex
  }

  // Describe the complete item independently of its potentially truncated visual content.
  var accessibilityLabel: String {
    var parts: [String] = []
    if hasImage, let image = item.image {
      let size = image.pixelSize
      parts.append(
        String(
          format: NSLocalizedString("history_item_image_accessibility_label_no_app", comment: ""),
          Int(size.width),
          Int(size.height)
        )
      )
    } else {
      parts.append(title)
    }
    if let application = application {
      parts.append(application)
    }
    if isPinned {
      parts.append(NSLocalizedString("history_item_pinned_accessibility_value", comment: ""))
    }
    if let index = multiSelectionIndex {
      parts.append(
        String(
          format: NSLocalizedString("history_item_selected_accessibility_value", comment: ""),
          index + 1,
          AppState.shared.navigator.selection.count
        )
      )
    }
    return parts.joined(separator: ", ")
  }

  init(_ item: HistoryItem, shortcuts: [KeyShortcut] = []) {
    self.item = item
    self.shortcuts = shortcuts
    self.title = item.title
    self.applicationImage = ApplicationImageCache.shared.getImage(item: item)

    synchronizeItemPin()
    synchronizeItemTitle()
    synchronizeItemText()
  }

  @MainActor
  func ensureThumbnailImage() {
    guard hasImage else { return }
    let target = Self.thumbnailImageSize
    let scale = Self.imageScale
    let key = Self.cacheKey(version: Self.thumbnailCacheVersion, size: target, scale: scale)
    let sharedKey = "\(ObjectIdentifier(item))-\(key)"

    if thumbnailCacheKey == key {
      if thumbnailImage != nil || thumbnailImageGenerationTask != nil { return }
    }

    // A row coming back into view can reuse a decode made by another decorator
    // or an earlier pass without touching the image pipeline at all.
    if let cached = ThumbnailImageCache.shared.image(for: sharedKey) {
      if thumbnailImage == nil { thumbnailImage = cached }
      thumbnailCacheKey = key
      return
    }

    thumbnailImageGenerationTask?.cancel()
    thumbnailDecodeGeneration += 1
    let generation = thumbnailDecodeGeneration
    // Keep the last good image on screen while decoding. Clearing it here
    // swapped the row to a text placeholder mid-scroll and made it jump.
    thumbnailCacheKey = key
    thumbnailImageGenerationTask = Task { [weak self] in
      await self?.generateThumbnailImage(
        target: target,
        scale: scale,
        generation: generation,
        key: key,
        sharedKey: sharedKey
      )
    }
  }

  @MainActor
  func ensurePreviewImage() {
    preparePreviewTask(
      targetSize: CGSize(width: Self.previewImageSize.width, height: Self.previewImageSize.height)
    )
  }

  @MainActor
  func asyncGetPreviewImage() async -> NSImage? {
    await asyncGetPreviewImage(
      targetSize: CGSize(width: Self.previewImageSize.width, height: Self.previewImageSize.height)
    )
  }

  @MainActor
  func asyncGetPreviewImage(targetSize: CGSize) async -> NSImage? {
    preparePreviewTask(targetSize: targetSize)
    _ = await previewImageGenerationTask?.result
    return previewImage
  }

  @MainActor
  private func preparePreviewTask(targetSize: CGSize) {
    guard hasImage else { return }
    let target = Self.normalizedPreviewTarget(targetSize)
    let scale = Self.imageScale
    let key = Self.cacheKey(version: Self.previewCacheVersion, size: target, scale: scale)

    if previewCacheKey == key {
      if previewImage != nil || previewImageGenerationTask != nil { return }
    }

    previewImageGenerationTask?.cancel()
    previewDecodeGeneration += 1
    let generation = previewDecodeGeneration
    previewImage = nil
    previewCacheKey = key
    previewImageGenerationTask = Task { [weak self] in
      await self?.generatePreviewImage(target: target, scale: scale, generation: generation, key: key)
    }
  }

  @MainActor
  func cleanupImages() {
    thumbnailImageGenerationTask?.cancel()
    previewImageGenerationTask?.cancel()
    thumbnailDecodeGeneration += 1
    previewDecodeGeneration += 1
    thumbnailImage?.recache()
    previewImage?.recache()
    thumbnailImage = nil
    previewImage = nil
    thumbnailCacheKey = ""
    previewCacheKey = ""
    item.clearDecodedImageCache()
  }

  @MainActor
  private func generateThumbnailImage(
    target: NSSize,
    scale: CGFloat,
    generation: Int,
    key: String,
    sharedKey: String
  ) async {
    guard let source = imageSource else { return }
    let decoded = await ImageDecodePipeline.decode(
      source,
      displayTarget: target,
      screenScale: scale,
      allowUpscaling: false
    )
    guard generation == thumbnailDecodeGeneration, let decoded else { return }
    let image = NSImage(cgImage: decoded.cgImage, size: decoded.displaySize)
    ThumbnailImageCache.shared.store(image, for: sharedKey)
    thumbnailImage = image
    thumbnailCacheKey = key
  }

  @MainActor
  private func generatePreviewImage(
    target: NSSize,
    scale: CGFloat,
    generation: Int,
    key: String
  ) async {
    guard let source = imageSource else { return }
    let decoded = await ImageDecodePipeline.decode(
      source,
      displayTarget: target,
      screenScale: scale,
      allowUpscaling: false
    )
    guard generation == previewDecodeGeneration, let decoded else { return }
    previewImage = NSImage(cgImage: decoded.cgImage, size: decoded.displaySize)
    previewCacheKey = key
  }

  private var imageSource: ImageSource? {
    if let url = item.localImageFileURL { return .file(url) }
    let values = item.allImageData
    guard !values.isEmpty else { return nil }
    return .datas(values)
  }

  func highlight(_ query: String, _ ranges: [Range<String.Index>]) {
    guard !query.isEmpty, !title.isEmpty else {
      attributedTitle = nil
      return
    }

    var attributedString = AttributedString(title.shortened(to: 500))
    for range in ranges {
      if let lowerBound = AttributedString.Index(range.lowerBound, within: attributedString),
         let upperBound = AttributedString.Index(range.upperBound, within: attributedString) {
        switch Defaults[.highlightMatch] {
        case .bold:
          attributedString[lowerBound..<upperBound].font = .bold(.body)()
        case .italic:
          attributedString[lowerBound..<upperBound].font = .italic(.body)()
        case .underline:
          attributedString[lowerBound..<upperBound].underlineStyle = .single
        default:
          attributedString[lowerBound..<upperBound].backgroundColor = .findHighlightColor
          attributedString[lowerBound..<upperBound].foregroundColor = .black
        }
      }
    }

    attributedTitle = attributedString
  }

  private func synchronizeItemPin() {
    _ = withObservationTracking {
      item.pin
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        if let pin = self.item.pin {
          self.shortcuts = KeyShortcut.create(character: pin)
        }
        // History assigns numeric shortcuts when unpinning. Preserve them when
        // this observation callback runs after the history has been updated.
        self.synchronizeItemPin()
      }
    }
  }

  private func synchronizeItemTitle() {
    _ = withObservationTracking {
      item.title
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        self.title = self.item.title
        self.synchronizeItemTitle()
      }
    }
  }

  private func synchronizeItemText() {
    previewText = withObservationTracking {
      SizedString(item.previewableText, maxParagraphBytes: Self.previewMaxParagraphSize)
    } onChange: { [weak self] in
      DispatchQueue.main.async { [weak self] in
        self?.synchronizeItemText()
      }
    }
  }
}


private struct DecodedImage: @unchecked Sendable {
  let cgImage: CGImage
  let displaySize: NSSize
}

private enum ImageSource: @unchecked Sendable {
  case data(Data)
  case datas([Data])
  case file(URL)
}

private struct ImageCandidate: @unchecked Sendable {
  // Store only Sendable values. The CGImageSource is created inside the
  // detached decode task so it never crosses an actor boundary.
  let data: Data
  let width: CGFloat
  let height: CGFloat
  let byteCount: Int

  nonisolated var area: CGFloat { width * height }
}

/// Decodes image data or a Finder image file off the main thread, preserving
/// the source aspect ratio and applying a single scale to fit the target size.
/// ImageIO produces the thumbnail directly at the requested pixel size instead
/// of first materializing the full-resolution bitmap — much cheaper while
/// scrolling through many large photos. Thumbnails and previews are decoded
/// independently at their own point size and screen pixel scale.
private enum ImageDecodePipeline {
  nonisolated static func decode(
    _ source: ImageSource,
    displayTarget: NSSize,
    screenScale: CGFloat,
    allowUpscaling: Bool
  ) async -> DecodedImage? {
    await DecodeConcurrencyGate.shared.acquire()
    let result: DecodedImage? = await Task.detached(priority: .utility) {
      let dataValues: [Data]
      switch source {
      case .data(let value):
        dataValues = [value]
      case .datas(let values):
        dataValues = values
      case .file(let url):
        guard let data = try? Data(contentsOf: url) else { return nil }
        dataValues = [data]
      }

      let candidates = dataValues.compactMap(candidate(from:))
      guard let best = candidates.max(by: { lhs, rhs in
        if lhs.area != rhs.area { return lhs.area < rhs.area }
        return lhs.byteCount < rhs.byteCount
      }) else { return nil }

      let scaleLimit = allowUpscaling ? CGFloat.greatestFiniteMagnitude : 1
      let scale = min(
        max(1, displayTarget.width) / best.width,
        max(1, displayTarget.height) / best.height,
        scaleLimit
      )
      guard scale.isFinite, scale > 0 else { return nil }

      let pixelScale = max(1, screenScale)
      let pixelWidth = max(1, Int((best.width * scale * pixelScale).rounded()))
      let pixelHeight = max(1, Int((best.height * scale * pixelScale).rounded()))
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: max(pixelWidth, pixelHeight),
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true
      ]
      guard let thumbnailSource = CGImageSourceCreateWithData(best.data as CFData, nil),
            let cgImage = CGImageSourceCreateThumbnailAtIndex(
              thumbnailSource, 0, options as CFDictionary
            ) else { return nil }

      // Size from the pixels we actually got, so the aspect ratio is never
      // stretched by ImageIO's rounding of the max-pixel limit.
      return DecodedImage(
        cgImage: cgImage,
        displaySize: NSSize(
          width: CGFloat(cgImage.width) / pixelScale,
          height: CGFloat(cgImage.height) / pixelScale
        )
      )
    }.value
    await DecodeConcurrencyGate.shared.release()
    return result
  }

  nonisolated private static func candidate(from data: Data) -> ImageCandidate? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          CGImageSourceGetCount(source) > 0,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let pixelWidth = properties[kCGImagePropertyPixelWidth] as? Int,
          let pixelHeight = properties[kCGImagePropertyPixelHeight] as? Int,
          pixelWidth > 0, pixelHeight > 0 else { return nil }
    return ImageCandidate(
      data: data,
      width: CGFloat(pixelWidth),
      height: CGFloat(pixelHeight),
      byteCount: data.count
    )
  }
}
