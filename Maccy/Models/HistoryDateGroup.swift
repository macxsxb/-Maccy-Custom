import Foundation

/// Date buckets shown as section headers in the clipboard history list.
/// Today and yesterday keep their relative labels; older days are grouped by
/// their concrete calendar day and titled with a localized date.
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
      return "dated-\(date.timeIntervalSince1970)"
    }
  }

  var title: String {
    switch self {
    case .today:
      return String(localized: String.LocalizationValue("history_group_today"))
    case .yesterday:
      return String(localized: String.LocalizationValue("history_group_yesterday"))
    case .dated(let date):
      let formatter = DateFormatter()
      let calendar = Calendar.current
      if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
      } else {
        formatter.setLocalizedDateFormatFromTemplate("yMMMd")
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
