import SwiftUI

/// A non-interactive date header. It is never part of the selection model,
/// accessibility navigation, keyboard shortcuts or paste targets.
struct HistorySectionHeaderView: View {
  let title: String

  var body: some View {
    Text(verbatim: title)
      .font(.system(size: NSFont.systemFontSize, weight: .bold))
      .frame(maxWidth: .infinity, alignment: .center)
      .padding(.horizontal, 11)
      .padding(.top, 7)
      .padding(.bottom, 1)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}
