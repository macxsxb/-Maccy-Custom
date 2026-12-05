import AppKit
import SwiftUI

/// The scrollable body of the preview. The toolbar and metadata footer live in
/// SplitPreviewView so this content never moves the fixed chrome.
struct PreviewItemView: View {
  var item: HistoryItemDecorator

  @ViewBuilder
  private func placeholder(width: CGFloat, height: CGFloat) -> some View {
    ZStack {
      Color.gray.opacity(0.15)
      ProgressView()
    }
    .frame(width: width, height: height)
    .clipShape(.rect(cornerRadius: 5))
  }

  @ViewBuilder
  private func imagePreview(image: NSImage?, width: CGFloat, height: CGFloat) -> some View {
    Group {
      if let image {
        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .frame(width: width, height: height)
          .clipShape(.rect(cornerRadius: 5))
      } else {
        placeholder(width: width, height: height)
      }
    }
  }

  var body: some View {
    Group {
      if item.hasImage {
        GeometryReader { geometry in
          AsyncView<NSImage?, _, _>(id: item.id) {
            await item.asyncGetPreviewImage()
          } content: { image in
            imagePreview(image: image, width: geometry.size.width, height: geometry.size.height)
          } placeholder: {
            placeholder(width: geometry.size.width, height: geometry.size.height)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if item.previewText.byteCount >= 1_000 {
        LargeTextView(text: item.previewText.string)
          .id("textpreview-\(item.id)")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          Text(item.previewText.string)
            .font(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}
