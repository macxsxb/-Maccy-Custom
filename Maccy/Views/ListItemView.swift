import Defaults
import SwiftUI

// Half the height of one text line. Used to pin the row's vertical alignment
// guide to the first line when a record wraps to two lines.
private let listItemFirstLineHalfHeight: CGFloat = (NSFont.systemFontSize + 3) / 2

enum SelectionAppearance {
  case none
  case topConnection
  case bottomConnection
  case topBottomConnection

  func rect(cornerRadius: CGFloat) -> some Shape {
    var cornerRadii = RectangleCornerRadii()
    switch self {
    case .none:
      cornerRadii.topLeading = cornerRadius
      cornerRadii.topTrailing = cornerRadius
      cornerRadii.bottomLeading = cornerRadius
      cornerRadii.bottomTrailing = cornerRadius
    case .topConnection:
      cornerRadii.bottomLeading = cornerRadius
      cornerRadii.bottomTrailing = cornerRadius
    case .bottomConnection:
      cornerRadii.topLeading = cornerRadius
      cornerRadii.topTrailing = cornerRadius
    case .topBottomConnection:
      break
    }
    return .rect(cornerRadii: cornerRadii)
  }
}

struct ListItemView<Title: View, ID: Hashable>: View {
  var id: ID
  var selectionId: UUID
  var appIcon: ApplicationImage?
  var image: NSImage?
  var imageTitle: String?
  var accessoryImage: NSImage?
  var attributedTitle: AttributedString?
  var shortcuts: [KeyShortcut]
  var isSelected: Bool
  var selectionIndex: Int?
  // Permanent, display-only ordinal shown before every history record.
  var displayNumber: Int?
  var help: LocalizedStringKey?
  var selectionAppearance: SelectionAppearance = .none
  // Complete description used when the row's visual content is hidden from accessibility.
  var accessibilityLabel: String = ""
  @ViewBuilder var title: () -> Title

  @Default(.showApplicationIcons) private var showIcons
  @Environment(AppState.self) private var appState
  @Environment(ModifierFlags.self) private var modifierFlags

  // Use the same selection number for the visible badge and accessibility value.
  private var displaySelectionIndex: String? {
    selectionIndex.map { "\($0 + 1)" }
  }

  var body: some View {
    HStack(spacing: 0) {
      if let displayNumber {
        // Small, low-key ordinal. The row alignment guide pins it to the
        // first text line when an entry wraps; the fixed width keeps all
        // ordinals in one column across date sections.
        Text("\(displayNumber)")
          .font(.system(size: NSFont.systemFontSize - 2))
          .foregroundStyle(
            isSelected ? Color.white.opacity(0.92) : Color.secondary.opacity(0.75)
          )
          .frame(width: 20, alignment: .trailing)
          .padding(.leading, 6)
          .padding(.trailing, 4)
          .accessibilityHidden(true)
      }

      if showIcons, let appIcon {
        VStack {
          Spacer(minLength: 0)
          AppImageView(appImage: appIcon, size: NSSize(width: 15, height: 15))
          Spacer(minLength: 0)
        }
        .padding(.leading, 4)
        .padding(.vertical, 5)
      }

      Spacer()
        .frame(width: showIcons ? 5 : 10)

      if let accessoryImage {
        Image(nsImage: accessoryImage)
          .accessibilityIdentifier("copy-history-item")
          .accessibilityHidden(true)
          .padding(.trailing, 5)
          .padding(.vertical, 5)
      }

      if let image {
        // Upstream Maccy shows the decoded thumbnail at its natural point
        // size (no forced frame), with 5pt vertical padding setting the row
        // height. Keep the filename beside it without changing that geometry.
        HStack(spacing: 5) {
          Image(nsImage: image)
            .accessibilityIdentifier("copy-history-item")
            .accessibilityHidden(true)

          if let imageTitle {
            Text(verbatim: imageTitle)
              .font(.system(size: NSFont.systemFontSize))
              .lineLimit(1)
              .truncationMode(.middle)
              .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
              .accessibilityHidden(true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
      } else {
        ListItemTitleView(attributedTitle: attributedTitle, title: title)
          .accessibilityHidden(true)
          // Let the text consume the space left by the ordinal and the
          // trailing shortcuts; two-line rows grow the row and selection
          // background naturally via minHeight below.
          .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 3)
          .padding(.trailing, 5)
          .alignmentGuide(VerticalAlignment.center) { dimensions in
            min(
              dimensions[VerticalAlignment.center],
              dimensions[VerticalAlignment.top] + listItemFirstLineHalfHeight
            )
          }
      }

      Spacer()

      HStack(spacing: 5) {
        if let displaySelectionIndex {
          Text(displaySelectionIndex)
            .font(.caption)
            .frame(minWidth: 10, alignment: .center)
            .padding(3)
            .background(
              Color.secondary.opacity(isSelected ? 0.5 : 0.8),
              in: Capsule()
            )
            .foregroundStyle(Color.white)
            .accessibilityHidden(true)
        }

        if !shortcuts.isEmpty {
          ZStack(alignment: .trailing) {
            ForEach(shortcuts) { shortcut in
              let visible = shortcut.isVisible(shortcuts, modifierFlags.flags)
              KeyboardShortcutView(shortcut: shortcut)
                .opacity(visible ? 1 : 0)
                .accessibilityHidden(true)
                .frame(width: visible ? nil : 0)
            }
          }
        }
      }
      .padding(.trailing, 10)
    }
    .frame(minHeight: Popup.itemHeight)
    .id(id)
    .frame(maxWidth: .infinity, alignment: .leading)
    .foregroundStyle(isSelected ? Color.white : .primary)
    // macOS 26 broke hovering if no background is present.
    // The slight opcaity white background is a workaround
    .background(
      isSelected ? Color.accentColor.opacity(0.8) : .white.opacity(0.001),
      in: selectionAppearance.rect(cornerRadius: Popup.cornerRadius)
    )
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(accessibilityLabel))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityValue(Text(displaySelectionIndex ?? ""))
    .hoverSelectionId(selectionId)
    .help(help ?? "")
  }
}
