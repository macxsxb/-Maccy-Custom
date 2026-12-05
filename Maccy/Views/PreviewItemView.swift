import AppKit
import KeyboardShortcuts
import SwiftUI

/// The preview is split into two independent regions:
///   • a body region that owns the remaining height and scrolls its own long
///     text / large image, and
///   • a metadata footer pinned to the bottom of the preview column.
///
/// The footer is deliberately NOT inside the body's ScrollView. Its four rows
/// always occupy the same height, so switching records only replaces field
/// text and can never move the divider or resize either column.
struct PreviewItemView: View {
  private static let largeTextThreshold = 1_000
  private static let imagePreviewMaxHeight: CGFloat = 320

  /// Fixed height of one metadata row. Four rows + divider + fixed bottom
  /// padding give the footer a constant height regardless of content.
  private static let infoRowHeight: CGFloat = 16
  private static let infoRowSpacing: CGFloat = 3
  private static let infoBottomPadding: CGFloat = 10

  var item: HistoryItemDecorator

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // MARK: Body — takes all remaining height, scrolls internally.
      PreviewBodyView(item: item)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

      // MARK: Metadata footer — never scrolls with the body.
      Divider()
      PreviewInfoView(item: item)
        .padding(.horizontal, Popup.horizontalPadding + 6)
        .padding(.bottom, Self.infoBottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .controlSize(.small)
  }
}

/// Scrollable body. Only this region scrolls; short content sits at the top
/// and long text / large images scroll inside it without affecting the footer.
private struct PreviewBodyView: View {
  var item: HistoryItemDecorator

  private static let largeTextThreshold = 1_000

  /// Fits any image into the space actually available in the preview body.
  /// `Image(nsImage:)` now carries the bitmap's real size ratio, so `.fit`
  /// scales uniformly and leaves letterbox padding instead of stretching.
  @ViewBuilder
  private func fittedImage(_ image: NSImage, in area: CGSize) -> some View {
    Image(nsImage: image)
      .resizable()
      .aspectRatio(contentMode: .fit)
      .frame(width: area.width, height: area.height, alignment: .center)
      .clipShape(.rect(cornerRadius: 5))
  }

  @ViewBuilder
  private func placeholder(in area: CGSize, failed: Bool) -> some View {
    ZStack {
      Color.gray.opacity(0.3)
      if failed {
        Image(systemName: "photo.badge.exclamationmark")
          .symbolRenderingMode(.multicolor)
      } else {
        ProgressView()
      }
    }
    .frame(width: area.width, height: area.height, alignment: .center)
    .clipShape(.rect(cornerRadius: 5))
  }

  var body: some View {
    Group {
      if item.hasImage {
        GeometryReader { geo in
          let area = CGSize(width: geo.size.width, height: geo.size.height)
          AsyncView<NSImage?, _, _>(id: item.id) {
            return await item.asyncGetPreviewImage()
          } content: { image in
            if let image = image {
              fittedImage(image, in: area)
            } else {
              placeholder(in: area, failed: true)
            }
          } placeholder: {
            placeholder(in: area, failed: false)
          }
          .frame(width: area.width, height: area.height, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if item.previewText.byteCount >= Self.largeTextThreshold {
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
    .padding(.horizontal, Popup.horizontalPadding + 6)
    .padding(.top, Popup.verticalPadding)
  }
}

/// Four fixed metadata rows. Every row has a stable height; missing values
/// render a placeholder ("—") so the footer height never changes between
/// records. This view is intentionally free of any ScrollView.
private struct PreviewInfoView: View {
  var item: HistoryItemDecorator

  private static let rowHeight: CGFloat = 16
  private static let rowSpacing: CGFloat = 3

  private var applicationText: String {
    item.application ?? "—"
  }
  private var firstCopyText: String {
    formatted(item.item.firstCopiedAt)
  }
  private var lastCopyText: String {
    formatted(item.item.lastCopiedAt)
  }
  private var copiesText: String {
    String(item.item.numberOfCopies)
  }

  private func formatted(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale.current
    formatter.dateStyle = .short
    formatter.timeStyle = .short
    return formatter.string(from: date)
  }

  @ViewBuilder
  private func row(label: Text, value: String) -> some View {
    HStack(spacing: 3) {
      label
      Text(value)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .frame(height: Self.rowHeight, alignment: .leading)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Self.rowSpacing) {
      HStack(spacing: 3) {
        Text("Application", tableName: "PreviewItemView")
        if let name = item.application {
          AppImageView(
            appImage: item.applicationImage,
            size: NSSize(width: 11, height: 11)
          )
          Text(name)
            .lineLimit(1)
            .truncationMode(.tail)
        } else {
          Text("—")
        }
      }
      .frame(height: Self.rowHeight, alignment: .leading)

      row(label: Text("FirstCopyTime", tableName: "PreviewItemView"), value: firstCopyText)
      row(label: Text("LastCopyTime", tableName: "PreviewItemView"), value: lastCopyText)
      row(label: Text("NumberOfCopies", tableName: "PreviewItemView"), value: copiesText)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
