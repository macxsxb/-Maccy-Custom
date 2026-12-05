import AppKit
import SwiftUI

/// Always-visible two-column layout with a draggable divider. The preview side
/// is fixed on the left; the record list keeps its native scrolling and native
/// hover behavior on the right.
struct SplitPreviewContainer<Preview: View, List: View>: View {
  @Environment(AppState.self) private var appState
  @State private var dragStartWidth: CGFloat?

  @ViewBuilder var preview: () -> Preview
  @ViewBuilder var list: () -> List

  var body: some View {
    GeometryReader { geometry in
      let totalWidth = geometry.size.width
      let previewWidth = appState.split.previewWidth(for: totalWidth)

      HStack(spacing: 0) {
        preview()
          .frame(
            minWidth: SplitViewController.minimumPreviewWidth,
            idealWidth: previewWidth,
            maxWidth: max(SplitViewController.minimumPreviewWidth, totalWidth - SplitViewController.minimumListWidth),
            alignment: .leading
          )
          .frame(width: previewWidth)
          .clipped()

        ZStack {
          Color.gray.opacity(0.001)
          Divider()
        }
        .frame(width: SplitViewController.dividerWidth)
        .excludeFromWindowMovableByBackground()
        .contentShape(Rectangle())
        .onHover { hovering in
          if hovering {
            if #available(macOS 15.0, *) {
              NSCursor.columnResize.push()
            } else {
              NSCursor.resizeLeftRight.push()
            }
          } else {
            NSCursor.pop()
          }
        }
        .gesture(
          DragGesture()
            .onChanged { value in
              if dragStartWidth == nil { dragStartWidth = previewWidth }
              guard let start = dragStartWidth else { return }
              appState.split.setPreviewWidth(
                start + value.translation.width,
                totalWidth: totalWidth
              )
            }
            .onEnded { _ in dragStartWidth = nil }
        )

        list()
          .frame(minWidth: SplitViewController.minimumListWidth, maxWidth: .infinity)
          .clipped()
      }
      .frame(width: totalWidth, height: geometry.size.height, alignment: .leading)
    }
  }
}

struct SplitPreviewView: View {
  @Environment(AppState.self) private var appState
  @State private var footerHeight: CGFloat = 84

  var body: some View {
    VStack(spacing: 0) {
      ToolbarView()
        .frame(height: 30)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 10)

      Divider()

      if let item = appState.previewItem, item.hasImage {
        PreviewFileNameHeaderView(name: item.imageFileName)
        Divider()
      }

      GeometryReader { viewport in
        let bodyWidth = max(1, viewport.size.width - 20)
        let bodyHeight = max(1, viewport.size.height - footerHeight - 18)
        ScrollView(.vertical) {
          Group {
            if let item = appState.previewItem {
              PreviewItemView(
                item: item,
                availableSize: CGSize(width: bodyWidth, height: bodyHeight)
              )
            } else if let stack = appState.history.pasteStack,
                      appState.navigator.pasteStackSelected {
              PasteStackPreviewView(pasteStack: stack)
            } else {
              VStack(spacing: 8) {
                Image(systemName: "doc.on.clipboard")
                  .font(.system(size: 28))
                  .foregroundStyle(.secondary)
                Text("preview_empty")
                  .foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          }
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .frame(minHeight: bodyHeight)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }

      Divider()

      PreviewInfoFooterView(item: appState.previewItem)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .readHeight($footerHeight)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct PreviewFileNameHeaderView: View {
  let name: String

  var body: some View {
    ScrollView(.vertical) {
      Text(verbatim: name)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxHeight: 64)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .help(name)
    .accessibilityIdentifier("preview-image-file-name")
  }
}

private struct PreviewInfoFooterView: View {
  let item: HistoryItemDecorator?

  private func row(_ key: String, tableName: String = "PreviewItemView", _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text(NSLocalizedString(key, tableName: tableName, comment: ""))
        .foregroundStyle(.secondary)
      Text(value)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 0)
    }
    .font(.system(size: 11))
  }

  private func dateText(_ date: Date?) -> String {
    guard let date else { return "—" }
    let formatter = DateFormatter()
    formatter.locale = .current
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter.string(from: date)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      row("Application", item?.application ?? "—")
      row("FirstCopyTime", dateText(item?.item.firstCopiedAt))
      row("LastCopyTime", dateText(item?.item.lastCopiedAt))
      row("NumberOfCopies", item.map { String($0.item.numberOfCopies) } ?? "—")
    }
    .accessibilityIdentifier("preview-info-footer")
  }
}
