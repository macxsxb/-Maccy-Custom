import AppKit
import Defaults
import SwiftUI

/// Scales the native scroll delta for the history list only.
///
/// This is deliberately not an animation-based smoother: every wheel/trackpad
/// event keeps its own phase and timing, so start/stop, inertia and hit-testing
/// remain completely native — the list simply travels ~20% less per gesture.
/// Events over the left preview or the divider are passed through untouched.
private final class HistoryScrollTuner {
  static let shared = HistoryScrollTuner()

  private let factor: CGFloat = 0.8
  private var monitor: Any?

  func install() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
      self?.scaledEvent(for: event) ?? event
    }
  }

  private func scaledEvent(for event: NSEvent) -> NSEvent? {
    guard let window = event.window,
          window.identifier == NSUserInterfaceItemIdentifier(Bundle.main.bundleIdentifier ?? ""),
          let contentView = window.contentView,
          event.locationInWindow.x >= listMinX(in: contentView),
          let cgEvent = event.cgEvent else { return event }

    // Mutate the original CGEvent in place so all private routing information
    // (target window, source, location) survives; only the delta fields change.
    // Snapshot first: writing a line-delta field also writes the fixed-point
    // field, so reading while writing would compound the scale.
    let lineY = cgEvent.getIntegerValueField(.scrollWheelEventDeltaAxis1)
    let lineX = cgEvent.getIntegerValueField(.scrollWheelEventDeltaAxis2)
    let fixedY = cgEvent.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
    let fixedX = cgEvent.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
    let pointY = cgEvent.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
    let pointX = cgEvent.getDoubleValueField(.scrollWheelEventPointDeltaAxis2)

    cgEvent.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64((CGFloat(lineY) * factor).rounded()))
    cgEvent.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64((CGFloat(lineX) * factor).rounded()))
    cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fixedY * factor)
    cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: fixedX * factor)
    cgEvent.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: pointY * factor)
    cgEvent.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: pointX * factor)

    return NSEvent(cgEvent: cgEvent) ?? event
  }

  private func listMinX(in view: NSView) -> CGFloat {
    AppState.shared.split.previewWidth(for: view.bounds.width) + SplitViewController.dividerWidth
  }
}

struct HistoryListView: View {
  @Binding var searchQuery: String
  @FocusState.Binding var searchFocused: Bool

  @Environment(AppState.self) private var appState
  @Environment(ModifierFlags.self) private var modifierFlags
  @Environment(\.scenePhase) private var scenePhase

  @Default(.pinTo) private var pinTo
  @Default(.previewDelay) private var previewDelay
  @Default(.showFooter) private var showFooter

  private var pinnedItems: [HistoryItemDecorator] {
    appState.history.pinnedItems
  }
  private var unpinnedItems: [HistoryItemDecorator] {
    appState.history.unpinnedItems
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
    // Ordinals follow the visible order: top pins, then the scrolled history,
    // then bottom pins. Numbering never restarts at a date header.
    let topPinCount = topPinsVisible ? pinnedItems.count : 0
    let bottomPinStartNumber = topPinCount + unpinnedItems.count
    // Assign ordinals in the exact visible order. Headers don't consume a
    // number, so records keep counting across date sections and top pins.
    let numberedRows: [(row: HistoryDateRow, number: Int)] = {
      var number = topPinCount
      return appState.history.groupedRows.map { row in
        switch row {
        case .item:
          number += 1
          return (row, number)
        case .header:
          return (row, 0)
        }
      }
    }()
    let historyEmpty = unpinnedItems.isEmpty
    let topSeparatorVisible = !historyEmpty && (topPinsVisible || pasteStackVisible)
    let bottomSeparatorVisible = !historyEmpty && bottomPinsVisible
    let scrollTopPadding = topSeparatorVisible ? Popup.verticalSeparatorPadding : topPadding
    let scrollBottomPadding = bottomSeparatorVisible ? Popup.verticalSeparatorPadding : bottomPadding

    VStack(spacing: 0) {
      if let stack = appState.history.pasteStack,
         !stack.items.isEmpty {
        PasteStackView(stack: stack)

        if topPinsVisible {
          separator()
        }
      }

      if topPinsVisible {
        PinsView(items: pinnedItems, startNumber: 0)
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
        // One flat lazy stack: date headers are display-only rows and never
        // participate in selection, shortcuts or VoiceOver navigation.
        LazyVStack(spacing: 0) {
          ForEach(numberedRows, id: \.row.id) { numberedRow in
            switch numberedRow.row {
            case .header(_, let title, let first):
              HistorySectionHeaderView(title: title)
                .padding(.top, first ? 0 : 12)
            case .item(let previous, let item, let next, let index):
              HistoryItemView(
                item: item,
                previous: previous,
                next: next,
                index: index,
                displayNumber: numberedRow.number
              )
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
    .onAppear { HistoryScrollTuner.shared.install() }
    .accessibilityIdentifier("history-scroll-view")

    VStack(spacing: 0) {
      if bottomSeparatorVisible {
        bottomSeparator()
      }

      if bottomPinsVisible {
        PinsView(items: pinnedItems, startNumber: bottomPinStartNumber)
      }
    }
    .padding(.bottom, bottomPinsVisible ? bottomPadding : 0)
    .readHeight(appState, into: \.popup.extraBottomHeight)
  }
}
