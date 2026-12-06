import Foundation

/// Display-only grouping of clipboard records by their natural local calendar day.
enum HistoryDateGroup: String, CaseIterable, Identifiable, Sendable {
  case today
  case yesterday
  case earlier

  var id: String { rawValue }

  var title: String {
    switch self {
    case .today:
      return NSLocalizedString("history_group_today", comment: "")
    case .yesterday:
      return NSLocalizedString("history_group_yesterday", comment: "")
    case .earlier:
      return NSLocalizedString("history_group_earlier", comment: "")
    }
  }

  static func key(for date: Date, calendar: Calendar = .current) -> String {
    if calendar.isDateInToday(date) { return Self.today.id }
    if calendar.isDateInYesterday(date) { return Self.yesterday.id }
    return "\(calendar.component(.year, from: date))-\(calendar.component(.month, from: date))-\(calendar.component(.day, from: date))"
  }

  static func label(for date: Date, calendar: Calendar = .current) -> String {
    if calendar.isDateInToday(date) { return Self.today.title }
    if calendar.isDateInYesterday(date) { return Self.yesterday.title }

    let isDifferentYear = calendar.component(.year, from: date) != calendar.component(.year, from: Date())
    let template = isDifferentYear ? "yMd" : "dM"
    let formatter = DateFormatter()
    formatter.locale = .current
    formatter.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: .current)
    return formatter.string(from: date)
  }
}

enum HistoryDateRow: Identifiable {
  case header(key: String, title: String, first: Bool)
  case item(
    previous: HistoryItemDecorator?,
    current: HistoryItemDecorator,
    next: HistoryItemDecorator?,
    index: Int,
    displayNumber: Int
  )

  var id: String {
    switch self {
    case .header(let key, _, _): return "date-header-\(key)"
    case .item(_, let item, _, _, _): return "history-item-\(item.id.uuidString)"
    }
  }
}
