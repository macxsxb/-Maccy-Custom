import AppKit
import Foundation

/// Where the bytes of an image-backed record live. Embedded data is already in
/// memory; file URLs have to be read from disk on a background task so that
/// scrolling and hovering never pay an synchronous I/O cost on the main thread.
enum ImageSource: Sendable {
  case embedded(Data)
  case file(URL)
}

/// Bounded, thread-safe image cache. NSCache evicts under memory pressure and
/// honours both a count and a cost limit, so thumbnail/preview memory cannot
/// grow without bound as the history grows.
final class BoundedImageCache {
  private let cache = NSCache<NSString, NSImage>()

  init(countLimit: Int, costLimit: Int) {
    cache.countLimit = countLimit
    cache.totalCostLimit = costLimit
  }

  func image(for key: String) -> NSImage? {
    cache.object(forKey: key as NSString)
  }

  func store(_ image: NSImage, for key: String) {
    cache.setObject(image, forKey: key as NSString, cost: 1)
  }

  func remove(for key: String) {
    cache.removeObject(forKey: key as NSString)
  }

  func removeAll() {
    cache.removeAllObjects()
  }
}

/// A decoded image together with the display size that preserves its true
/// aspect ratio. Building an NSImage with a fixed target size (instead of this
/// size) relabels a 2:1 image as 1:1, which makes SwiftUI's `.aspectRatio(.fit)`
/// squeeze it. Keeping the two together guarantees the ratio survives the
/// hand-off from the background decoder to the main actor.
struct DecodedImage: Sendable {
  let cgImage: CGImage
  /// Point size whose width/height ratio equals the decoded bitmap's ratio.
  let displaySize: NSSize
}

/// Decodes and resizes image data entirely off the main thread using CoreGraphics
/// (CGImage/NSBitmapImageRep are not main-actor isolated in Swift 6). The caller
/// receives a CGImage and builds the NSImage on the main actor.
enum ImageDecodePipeline {
  static let thumbnailCache = BoundedImageCache(countLimit: 240, costLimit: 48 * 1024 * 1024)
  static let previewCache = BoundedImageCache(countLimit: 48, costLimit: 96 * 1024 * 1024)

  /// Resolves image bytes for a source, doing any disk I/O on a detached task.
  /// Embedded pasteboard data is returned immediately; file URLs are read in
  /// the background so scrolling over file-backed images stays smooth.
  static func loadData(for source: ImageSource) async -> Data? {
    switch source {
    case .embedded(let data):
      return data
    case .file(let url):
      return await Task.detached(priority: .utility) {
        try? Data(contentsOf: url, options: [.mappedIfSafe])
      }.value
    }
  }

  /// Decodes `data` and draws it scaled to fit `size`, using ONE shared scale
  /// factor for both axes. `NSBitmapImageRep.cgImage` already applies EXIF
  /// orientation (verified: orientation 5-8 swaps width/height), so `sourceW`
  /// and `sourceH` are the dimensions in the photo's display orientation.
  ///
  /// Returns a Sendable `DecodedImage` carrying the decoded bitmap and the
  /// point size that matches its true ratio. No NSImage method is touched off
  /// the main actor.
  static func decode(_ data: Data, to size: NSSize) async -> DecodedImage? {
    await Task.detached(priority: .userInitiated) {
      guard let bitmap = NSBitmapImageRep(data: data),
            let source = bitmap.cgImage else { return nil }

      let sourceW = CGFloat(source.width)
      let sourceH = CGFloat(source.height)
      guard sourceW > 0, sourceH > 0, size.width > 0, size.height > 0 else { return nil }

      // A single scale for both axes: never stretch one side to fill the box.
      // Never scale up either, so small images keep their native pixels.
      let scale = min(size.width / sourceW, size.height / sourceH, 1)
      let w = max(1, Int((sourceW * scale).rounded()))
      let h = max(1, Int((sourceH * scale).rounded()))

      guard let context = CGContext(
        data: nil,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
      ) else { return nil }

      context.interpolationQuality = .high
      context.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
      guard let cgImage = context.makeImage() else { return nil }

      // The point size MUST use the decoded w/h ratio. Using the requested
      // `size` here is what previously relabelled a wide image as square and
      // made SwiftUI squeeze it.
      return DecodedImage(
        cgImage: cgImage,
        displaySize: NSSize(width: w, height: h)
      )
    }.value
  }

  /// Warms the thumbnail cache entirely off the main thread. The caller passes
  /// plain `(key, Data)` values so no @Observable decorator is touched. Decoding
  /// and scaling stay in detached tasks; NSImage objects are built on the main
  /// actor and stored in the cache. Rows pick them up later in `onAppear`
  /// through `ensureThumbnailImage()` without any decode work during a scroll.
  @MainActor
  static func warmThumbnails(_ entries: [(key: String, source: ImageSource)], to size: NSSize) {
    let pending = entries.filter { thumbnailCache.image(for: $0.key) == nil }
    guard !pending.isEmpty else { return }
    Task.detached(priority: .utility) {
      var decoded: [(String, DecodedImage)] = []
      decoded.reserveCapacity(pending.count)
      for entry in pending {
        guard let data = await loadData(for: entry.source),
              let image = await decode(data, to: size) else { continue }
        decoded.append((entry.key, image))
      }
      await MainActor.run {
        for (key, image) in decoded {
          // Preserve the decoded ratio instead of forcing the slot size.
          thumbnailCache.store(
            NSImage(cgImage: image.cgImage, size: image.displaySize),
            for: key
          )
        }
      }
    }
  }
}

// Based on https://stackoverflow.com/questions/73062803/resizing-nsimage-keeping-aspect-ratio-reducing-the-image-size-while-trying-to-sc.
extension NSImage {
  /// Returns the pixel dimensions of the image.
  /// On Retina displays, this differs from `size` which returns logical points.
  var pixelSize: NSSize {
    if let bitmapRep = representations.first(where: { $0 is NSBitmapImageRep }) as? NSBitmapImageRep {
      return NSSize(width: CGFloat(bitmapRep.pixelsWide), height: CGFloat(bitmapRep.pixelsHigh))
    }
    // Fallback to logical size if no bitmap representation is available
    return size
  }
  func resized(to newSize: NSSize) -> NSImage {
    let ratioX = newSize.width / size.width
    let ratioY = newSize.height / size.height
    let ratio = ratioX < ratioY ? ratioX : ratioY
    let newHeight = size.height * ratio
    let newWidth = size.width * ratio
    let newSize = NSSize(width: newWidth, height: newHeight)

    // Don't attempt to size up.
    if newSize.height >= size.height {
      return self
    }

    return NSImage(size: newSize, flipped: false) { destRect in
      if let context = NSGraphicsContext.current {
        context.imageInterpolation = .high
        self.draw(in: destRect, from: NSRect.zero, operation: .copy, fraction: 1)
      }

      return true
    }
  }
}
