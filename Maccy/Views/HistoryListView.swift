import Defaults
import SwiftUI

struct HistoryListView: View {
  @Binding var searchQuery: String
  @FocusState.Binding var searchFocused: Bool

  @Environment(AppState.self) private var appState
  @Environment(ModifierFlags.self) private var modifierFlags
  @Environment(\.scenePhase) private var scenePhase

  @Default(.pinTo) private var pinTo
  @Default(.previewDelay) private var previewDelay
  @Default(.showFooter) private var showFooter
  @Default(.sortBy) private var sortBy

  private var pinnedItems: [HistoryItemDecorator] {
    appState.history.pinnedItems
  }
  private var unpinnedItems: [HistoryItemDecorator] {
    appState.history.unpinnedItems
  }

  // Date headers only make sense when the list is in date order and we are not
  // showing search results, which are ordered by relevance.
  private var dateGroupsEnabled: Bool {
    searchQuery.isEmpty && sortBy != .numberOfCopies
  }

  // One flat list of rows (headers + items) rendered by a single LazyVStack.
  // Nesting a LazyVStack per date group defeats lazy loading and makes every
  // record render at once, which stutters while scrolling and when the preview
  // opens. Keeping rows flat makes the scroll view lazy again.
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

  private var dateRows: [HistoryRow] {
    guard dateGroupsEnabled else { return [] }

    var groups: [(group: HistoryDateGroup, items: [HistoryItemDecorator])] = []
    var groupIndices: [HistoryDateGroup: Int] = [:]
    for item in unpinnedItems {
      let date: Date?
      switch sortBy {
      case .lastCopiedAt:
        date = item.item.lastCopiedAt
      case .firstCopiedAt:
        date = item.item.firstCopiedAt
      case .numberOfCopies:
        date = nil
      }
      guard let date else { continue }
      let group = HistoryDateGroup.group(for: date)
      if let index = groupIndices[group] {
        groups[index].items.append(item)
      } else {
        groupIndices[group] = groups.count
        groups.append((group, [item]))
      }
    }

    var rows: [HistoryRow] = []
    rows.reserveCapacity(unpinnedItems.count + groups.count)
    for (sectionIndex, section) in groups.enumerated() {
      rows.append(.header(section.group, extraTopSpacing: sectionIndex > 0))
      let items = section.items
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
    // Build the grouped rows exactly once per body evaluation.
    let rows = dateGroupsEnabled ? dateRows : []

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
        Group {
          if dateGroupsEnabled {
            // A single flat LazyVStack keeps scrolling lazy. Headers are plain
            // rows; the extra gap before a header separates calendar days.
            LazyVStack(spacing: Popup.recordSpacing) {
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
          } else {
            MultipleSelectionListView(items: unpinnedItems) { previous, item, next, index in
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
            appState.navigator.select(item: appState.history.firstUnpinnedItem ?? appState.history.firstPinnedItem)
            appState.preview.enableAutoOpen()
            appState.preview.resetAutoOpenSuppression()
            appState.preview.startAutoOpen()
          } else {
            modifierFlags.flags = []
            appState.navigator.isKeyboardNavigating = true
            appState.preview.cancelAutoOpen()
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
