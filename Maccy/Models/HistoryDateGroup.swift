import Foundation

/// Coarse date buckets shown as section headers in the clipboard history list.
enum HistoryDateGroup: String, CaseIterable, Identifiable {
  case today
  case yesterday
  case earlier

  var id: String { rawValue }

  var titleKey: String {
    switch self {
    case .today:
      return "history_group_today"
    case .yesterday:
      return "history_group_yesterday"
    case .earlier:
      return "history_group_earlier"
    }
  }

  static func group(for date: Date, calendar: Calendar = .current) -> HistoryDateGroup {
    if calendar.isDateInToday(date) {
      return .today
    }
    if calendar.isDateInYesterday(date) {
      return .yesterday
    }
    return .earlier
  }
}
