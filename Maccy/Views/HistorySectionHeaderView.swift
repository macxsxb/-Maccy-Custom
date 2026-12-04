import SwiftUI

/// Lightweight section title above a date group. It is display-only and never
/// participates in hit testing, selection, or keyboard navigation.
struct HistorySectionHeaderView: View {
  let titleKey: LocalizedStringKey

  var body: some View {
    HStack {
      Text(titleKey)
        .font(.caption2)
        .foregroundStyle(.secondary)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 5)
    .padding(.top, 2)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
