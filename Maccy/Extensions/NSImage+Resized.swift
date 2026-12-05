import AppKit
import Foundation

/// NSImage is not Sendable, but a decoded image is immutable once produced and
/// safe to move back to the main actor. This wrapper only crosses actor bounds.
struct SendableNSImage: @unchecked Sendable {
  let image: NSImage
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

/// Decodes and resizes image data off the main thread. Each call runs in a
/// detached task so scrolling and hover never wait on image decoding. Request
/// cancellation is honoured by callers via `Task.isCancelled` / generation ids.
enum ImageDecodePipeline {
  static let thumbnailCache = BoundedImageCache(countLimit: 240, costLimit: 48 * 1024 * 1024)
  static let previewCache = BoundedImageCache(countLimit: 48, costLimit: 96 * 1024 * 1024)

  static func decode(_ data: Data, to size: NSSize) async -> SendableNSImage? {
    await Task.detached(priority: .userInitiated) {
      guard let source = NSImage(data: data) else { return nil }
      return SendableNSImage(image: source.resized(to: size))
    }.value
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
