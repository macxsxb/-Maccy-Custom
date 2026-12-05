import AppKit.NSWorkspace
import Defaults
import Foundation
import Observation
import Sauce

@Observable
class HistoryItemDecorator: Identifiable, Hashable, HasVisibility {
  private static let previewMaxParagraphSize = 10_000

  static func == (lhs: HistoryItemDecorator, rhs: HistoryItemDecorator) -> Bool {
    return lhs.id == rhs.id
  }

  /// Preview decoding is capped to the visible preview column, not the screen.
  static var previewImageSize: NSSize {
    NSSize(width: Popup.previewWidth * 2, height: Popup.previewDecodeMaxHeight)
  }
  /// Thumbnails use a fixed small box so list rows never change height.
  static var thumbnailImageSize: NSSize {
    NSSize(width: Popup.thumbnailBoxWidth * 2, height: Popup.thumbnailBoxHeight * 2)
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

  /// Resolved once and cached. This is read by accessibility labels, the
  /// preview pane and selection announcements on every hover; resolving the
  /// app URL each time is needless work.
  @ObservationIgnored
  private lazy var cachedApplication: String? = Self.resolveApplication(for: item)

  var application: String? { cachedApplication }

  private static func resolveApplication(for item: HistoryItem) -> String? {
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

  var hasImage: Bool { item.imageSource != nil }
  var hasFileURLs: Bool { !item.fileURLs.isEmpty }
  var hasPlainText: Bool { item.text != nil }
  var hasRichText: Bool { item.rtf != nil || item.html != nil }

  /// Monotonic generation counters invalidate in-flight decodes when an item
  /// is reused, cleaned up, or a newer preview request supersedes an older one.
  @ObservationIgnored private var previewGeneration: UInt = 0
  @ObservationIgnored private var thumbnailGeneration: UInt = 0

  var previewImage: NSImage?
  private(set) var previewText = SizedString("")
  var thumbnailImage: NSImage?
  var applicationImage: ApplicationImage

  /// True width/height ratio derived from this record's decoded bitmap.
  /// Because decoded NSImages now carry their real display size, this stays
  /// correct automatically: it is nil before decode, updates the moment decode
  /// finishes (driving a single re-layout), and clears on cleanup. Deriving it
  /// from the per-item image means switching records can never reuse a
  /// previous image's ratio.
  var imageAspectRatio: CGFloat? {
    let image = previewImage ?? thumbnailImage
    guard let image, image.size.height > 0 else { return nil }
    return image.size.width / image.size.height
  }

  /// Byte size shown in previews. For file-backed images it reads only file
  /// attributes, never the whole file into memory on the main thread.
  @ObservationIgnored
  private(set) lazy var imageSize: String? = {
    if let data = item.embeddedImageData {
      return ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }
    if let url = item.imageFileURL,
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
    // Use an already-decoded image when available. For file-backed images this
    // avoids a synchronous disk read just to build an accessibility string.
    let decodedImage = thumbnailImage ?? previewImage
    if hasImage, let image = decodedImage {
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
    guard let source = item.imageSource else { return }
    if thumbnailImage != nil { return }
    if let cached = ImageDecodePipeline.thumbnailCache.image(for: thumbnailCacheKey) {
      thumbnailImage = cached
      return
    }

    thumbnailGeneration += 1
    let generation = thumbnailGeneration
    let target = HistoryItemDecorator.thumbnailImageSize
    let key = thumbnailCacheKey

    // Inherits the main actor (self is not Sendable); file reads and the
    // expensive decode both run in ImageDecodePipeline's detached tasks.
    Task { [weak self] in
      guard let data = await ImageDecodePipeline.loadData(for: source) else { return }
      let decoded = await ImageDecodePipeline.decode(data, to: target)
      guard let self, self.thumbnailGeneration == generation else { return }
      guard let decoded else { return }
      let image = NSImage(cgImage: decoded.cgImage, size: decoded.displaySize)
      ImageDecodePipeline.thumbnailCache.store(image, for: key)
      self.thumbnailImage = image
    }
  }

  /// Resolves the preview image off the main thread and coalesces requests:
  /// only the newest generation may publish its result, so fast scrolling
  /// never queues a backlog of stale decodes or shows an old record's image.
  @MainActor
  func asyncGetPreviewImage() async -> NSImage? {
    if let image = previewImage { return image }
    if let cached = ImageDecodePipeline.previewCache.image(for: previewCacheKey) {
      previewImage = cached
      return cached
    }
    guard let source = item.imageSource else { return nil }

    previewGeneration += 1
    let generation = previewGeneration
    let target = HistoryItemDecorator.previewImageSize
    let key = previewCacheKey
    guard let data = await ImageDecodePipeline.loadData(for: source) else { return nil }
    let decoded = await ImageDecodePipeline.decode(data, to: target)

    // Drop stale results and let the caller's AsyncView task cancellation win.
    guard !Task.isCancelled, previewGeneration == generation else { return nil }
    guard let decoded else { return nil }
    let image = NSImage(cgImage: decoded.cgImage, size: decoded.displaySize)
    ImageDecodePipeline.previewCache.store(image, for: key)
    previewImage = image
    return image
  }

  @MainActor
  func cleanupImages() {
    thumbnailGeneration += 1
    previewGeneration += 1
    ImageDecodePipeline.thumbnailCache.remove(for: thumbnailCacheKey)
    ImageDecodePipeline.previewCache.remove(for: previewCacheKey)
    thumbnailImage = nil
    previewImage = nil
    item.clearDecodedImageCache()
  }

  private var thumbnailCacheKey: String { "thumb-\(id.uuidString)" }
  private var previewCacheKey: String { "preview-\(id.uuidString)" }

  /// Off-main-thread thumbnail warm-up entries for a history snapshot. The
  /// returned tuples are plain values, safe to hand to a detached task.
  static func thumbnailWarmupEntries(
    for items: [HistoryItemDecorator]
  ) -> [(key: String, source: ImageSource)] {
    items.compactMap { item in
      guard let source = item.item.imageSource else { return nil }
      return (item.thumbnailCacheKey, source)
    }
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
