import SwiftUI

/// Lightweight section title above a date group. It is display-only and never
/// participates in hit testing, selection, or keyboard navigation.
struct HistorySectionHeaderView: View {
  let title: String

  var body: some View {
    Text(verbatim: title)
      .font(.headline.weight(.bold))
      .foregroundStyle(.primary)
      .frame(maxWidth: .infinity, alignment: .center)
      .padding(.horizontal, 11)
      .padding(.top, 7)
      .padding(.bottom, 1)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}
