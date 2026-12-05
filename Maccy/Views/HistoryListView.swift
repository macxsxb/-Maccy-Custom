import AppKit
import Defaults
import Foundation
import SwiftUI

/// Date buckets for the clipboard history. Grouping always uses the local
/// calendar day of `lastCopiedAt`; the original ordering inside each bucket is
/// preserved by the list renderer.
enum HistoryDateGroup: Hashable, Identifiable {
  case today
  case yesterday
  case dated(Date)

  var id: String {
    switch self {
    case .today:
      return "today"
    case .yesterday:
      return "yesterday"
    case .dated(let date):
      return "dated-\(Int(date.timeIntervalSince1970))"
    }
  }

  var title: String {
    switch self {
    case .today:
      return String(localized: "history_group_today")
    case .yesterday:
      return String(localized: "history_group_yesterday")
    case .dated(let date):
      let calendar = Calendar.current
      let formatter = DateFormatter()
      formatter.locale = Locale.current
      formatter.timeZone = TimeZone.current

      let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
      let languageCode = Locale.current.language.languageCode?.identifier ?? ""
      if languageCode.hasPrefix("zh") {
        formatter.dateFormat = sameYear ? "M月d日" : "yyyy年M月d日"
      } else {
        formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "yMMMd")
      }
      return formatter.string(from: date)
    }
  }

  static func group(for date: Date, calendar: Calendar = .current) -> HistoryDateGroup {
    if calendar.isDateInToday(date) {
      return .today
    }
    if calendar.isDateInYesterday(date) {
      return .yesterday
    }
    return .dated(calendar.startOfDay(for: date))
  }
}

/// Display-only section title. It is hidden from hit testing and accessibility
/// so it cannot be hovered, selected, copied, pasted or assigned a shortcut.
struct HistorySectionHeaderView: View {
  let title: String

  var body: some View {
    Text(verbatim: title)
      .font(.system(size: NSFont.systemFontSize, weight: .bold))
      .foregroundStyle(.primary)
      .frame(maxWidth: .infinity, alignment: .center)
      .padding(.horizontal, 11)
      .padding(.top, 7)
      .padding(.bottom, 1)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

struct HistoryListView: View {
  @Binding var searchQuery: String
  @FocusState.Binding var searchFocused: Bool

  @Environment(AppState.self) private var appState
  @Environment(ModifierFlags.self) private var modifierFlags
  @Environment(\.scenePhase) private var scenePhase

  @Default(.pinTo) private var pinTo
  @Default(.showFooter) private var showFooter

  private var pinnedItems: [HistoryItemDecorator] {
    appState.history.pinnedItems
  }
  private var unpinnedItems: [HistoryItemDecorator] {
    appState.history.unpinnedItems
  }

  private enum HistoryRow: Identifiable {
    case header(HistoryDateGroup, extraTopSpacing: Bool)
    case item(
      previous: HistoryItemDecorator?,
      current: HistoryItemDecorator,
      next: HistoryItemDecorator?,
      index: Int
    )

    var id: String {
      switch self {
      case .header(let group, _):
        return "header-\(group.id)"
      case .item(_, let item, _, _):
        return "item-\(item.id.uuidString)"
      }
    }
  }

  /// Groups are computed once per data change and reused across hover-driven
  /// body reevaluations. The signature covers ordering, membership and the
  /// timestamps that decide date buckets, so a scroll or hover never rebuilds
  /// the dictionary, re-sorts groups or recomputes every header.
  private final class RowsCache {
    private struct Signature: Equatable {
      let count: Int
      let ids: [UUID]
      let timestamps: [TimeInterval]
    }

    private var signature: Signature?
    private var cached: [HistoryRow] = []

    func rows(for items: [HistoryItemDecorator]) -> [HistoryRow] {
      // Avoid building N interpolated strings on every hover-driven body pass.
      // Two parallel value arrays compare far cheaper and allocate less.
      let newSignature = Signature(
        count: items.count,
        ids: items.map(\.id),
        timestamps: items.map(\.item.lastCopiedAt.timeIntervalSince1970)
      )
      guard newSignature != signature else { return cached }
      signature = newSignature
      cached = Self.buildRows(from: items)
      return cached
    }

    private static func buildRows(from items: [HistoryItemDecorator]) -> [HistoryRow] {
      var groups: [HistoryDateGroup: [HistoryItemDecorator]] = [:]
      var newestDate: [HistoryDateGroup: Date] = [:]

      for item in items {
        let date = item.item.lastCopiedAt
        let group = HistoryDateGroup.group(for: date)
        groups[group, default: []].append(item)
        newestDate[group] = max(newestDate[group] ?? date, date)
      }

      let orderedGroups = groups.keys.sorted {
        (newestDate[$0] ?? .distantPast) > (newestDate[$1] ?? .distantPast)
      }

      var rows: [HistoryRow] = []
      rows.reserveCapacity(items.count + orderedGroups.count)

      for (sectionIndex, group) in orderedGroups.enumerated() {
        guard let items = groups[group], !items.isEmpty else { continue }
        rows.append(.header(group, extraTopSpacing: sectionIndex > 0))

        for (itemIndex, item) in items.enumerated() {
          let previous = itemIndex > 0 ? items[itemIndex - 1] : nil
          let next = itemIndex < items.count - 1 ? items[itemIndex + 1] : nil
          rows.append(
            .item(previous: previous, current: item, next: next, index: itemIndex)
          )
        }
      }
      return rows
    }
  }

  @State private var rowsCache = RowsCache()

  /// One flat list of headers and records keeps the scroll view lazy. Groups
  /// are created only from records that actually exist, so search results
  /// never produce empty sections. Repeated calls with unchanged data return
  /// the cached array instead of rebuilding it.
  private var dateRows: [HistoryRow] {
    rowsCache.rows(for: unpinnedItems)
  }

  private var showPinsSeparator: Bool {
    pinsVisible && !unpinnedItems.isEmpty
  }

  private var pinsVisible: Bool {
    return !pinnedItems.isEmpty
  }

  private var pasteStackVisible: Bool {
    if let stack = appState.history.pasteStack,
       !stack.items.isEmpty {
      return true
    }
    return false
  }

  private var topPadding: CGFloat {
    return Popup.verticalSeparatorPadding
  }

  private var bottomPadding: CGFloat {
    return showFooter
      ? Popup.verticalSeparatorPadding
      : (Popup.verticalSeparatorPadding - 1)
  }

  private func topSeparator() -> some View {
    Divider()
      .padding(.horizontal, Popup.horizontalSeparatorPadding)
      .padding(.top, Popup.verticalSeparatorPadding)
  }

  @ViewBuilder
  private func bottomSeparator() -> some View {
    Divider()
      .padding(.horizontal, Popup.horizontalSeparatorPadding)
      .padding(.bottom, Popup.verticalSeparatorPadding)
  }

  @ViewBuilder
  private func separator() -> some View {
    Divider()
      .padding(.horizontal, Popup.horizontalSeparatorPadding)
      .padding(.vertical, Popup.verticalSeparatorPadding)
  }

  var body: some View {
    let topPinsVisible = pinTo == .top && pinsVisible
    let bottomPinsVisible = pinTo == .bottom && pinsVisible
    let historyEmpty = unpinnedItems.isEmpty
    let topSeparatorVisible = !historyEmpty && (topPinsVisible || pasteStackVisible)
    let bottomSeparatorVisible = !historyEmpty && bottomPinsVisible
    let scrollTopPadding = topSeparatorVisible ? Popup.verticalSeparatorPadding : topPadding
    let scrollBottomPadding = bottomSeparatorVisible ? Popup.verticalSeparatorPadding : bottomPadding
    let rows = dateRows

    VStack(spacing: 0) {
      if let stack = appState.history.pasteStack,
         !stack.items.isEmpty {
        PasteStackView(stack: stack)

        if topPinsVisible {
          separator()
        }
      }

      if topPinsVisible {
        PinsView(items: pinnedItems)
      }

      if topSeparatorVisible {
        topSeparator()
      } else if showFooter && historyEmpty {
        Spacer()
          .frame(height: Popup.verticalSeparatorPadding)
      }
    }
    .padding(.top, topSeparatorVisible ? topPadding : 0)
    .readHeight(appState, into: \.popup.extraTopHeight)

    ScrollView {
      ScrollViewReader { proxy in
        LazyVStack(spacing: 0) {
          ForEach(rows) { row in
            switch row {
            case .header(let group, let extraTopSpacing):
              HistorySectionHeaderView(title: group.title)
                .padding(.top, extraTopSpacing ? Popup.dateGroupSpacing : 0)
            case .item(let previous, let item, let next, let index):
              HistoryItemView(item: item, previous: previous, next: next, index: index)
            }
          }
        }
        .padding(.top, scrollTopPadding)
        .padding(.bottom, scrollBottomPadding)
        .task(id: appState.navigator.scrollTarget) {
          guard appState.navigator.scrollTarget != nil else { return }

          try? await Task.sleep(for: .milliseconds(10))
          guard !Task.isCancelled else { return }

          if let selection = appState.navigator.scrollTarget {
            proxy.scrollTo(selection)
            appState.navigator.scrollTarget = nil
          }
        }
        .onChange(of: scenePhase) {
          if scenePhase == .active {
            searchFocused = true
            appState.navigator.isKeyboardNavigating = true
            appState.ensurePreviewSelection()
          } else {
            modifierFlags.flags = []
            appState.navigator.isKeyboardNavigating = true
          }
        }
        // Calculate the total height inside a scroll view.
        .background {
          GeometryReader { geo in
            Color.clear
              .task(id: appState.popup.needsResize) {
                try? await Task.sleep(for: .milliseconds(10))
                guard !Task.isCancelled else { return }

                if appState.popup.needsResize {
                  appState.popup.resize(height: geo.size.height)
                }
              }
          }
        }
      }
      .contentMargins(.leading, 10, for: .scrollIndicators)
      .contentMargins(.top, scrollTopPadding, for: .scrollIndicators)
      .contentMargins(.bottom, scrollBottomPadding, for: .scrollIndicators)
    }
    .accessibilityIdentifier("history-scroll-view")

    VStack(spacing: 0) {
      if bottomSeparatorVisible {
        bottomSeparator()
      }

      if bottomPinsVisible {
        PinsView(items: pinnedItems)
      }
    }
    .padding(.bottom, bottomPinsVisible ? bottomPadding : 0)
    .readHeight(appState, into: \.popup.extraBottomHeight)
  }
}
