import SwiftUI

/// Lightweight section title above a date group. It is display-only and never
/// participates in hit testing, selection, or keyboard navigation.
struct HistorySectionHeaderView: View {
  let title: String

  var body: some View {
    HStack {
      Text(verbatim: title)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
      Spacer(minLength: 0)
    }
    // Line the label up with the text inside the record borders instead of
    // hugging the popup edge.
    .padding(.horizontal, 11)
    .padding(.top, 7)
    .padding(.bottom, 1)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
