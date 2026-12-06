import SwiftUI

struct ListItemTitleView<Title: View>: View {
  var attributedTitle: AttributedString?
  @ViewBuilder var title: () -> Title

  var body: some View {
    // Show the beginning of the text, wrapped to at most two lines. SwiftUI
    // adds the ellipsis at the end of the second line; nothing is elided from
    // the middle. The underlying item still carries the complete string.
    if let attributedTitle {
      Text(attributedTitle)
        .accessibilityIdentifier("copy-history-item")
        .lineLimit(2)
        .truncationMode(.tail)
    } else {
      title()
        .accessibilityIdentifier("copy-history-item")
        .lineLimit(2)
        .truncationMode(.tail)
        // Workaround for macOS 26 to avoid flipped text
        // https://github.com/p0deje/Maccy/issues/1113
        .drawingGroup()
    }
  }
}
