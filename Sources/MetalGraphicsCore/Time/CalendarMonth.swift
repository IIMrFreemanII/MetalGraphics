import Foundation

/// A month as a 6 × 7 grid of days, for a calendar to draw and pick from: built once for a shown
/// month, so reading a cell does no `Calendar` or `Date` arithmetic. The grid starts on the
/// calendar's first weekday; the days before the 1st and after the last come from the
/// neighbouring months. The selected, today's and the pickable days are offsets in days from the
/// first of the month. Shared by the retained `CalendarView` and the immediate `calendar`.
public struct CalendarMonth: Sendable {
  public static let columns = 7
  public static let rows = 6
  public static let cellCount = 42

  public let calendar: Calendar
  /// Midnight of the first of the month.
  public let first: Date
  /// How many cells of the grid come before the 1st.
  public let lead: Int
  /// The days in this month and in the one before.
  public let dayCount: Int
  public let previousDayCount: Int
  /// The selected day and today, in days from `first`.
  public let selectedDay: Int
  public let todayDay: Int
  /// The days that can be picked, in days from `first`, both ends included.
  public let pickableFrom: Int
  public let pickableTo: Int
  /// What it was built from, for `shifted(byMonths:)`.
  public let selection: Date
  public let range: ClosedRange<Date>?
  public let today: Date

  /// The month holding `month`, with `selection`, the days of `range` that can be picked (nil:
  /// all) and `today` marked.
  public init(month: Date, selection: Date, range: ClosedRange<Date>?, today: Date, calendar: Calendar = .current) {
    let first = calendar.date(from: calendar.dateComponents([.year, .month], from: month)) ?? month
    self.calendar = calendar
    self.first = first
    self.selection = selection
    self.range = range
    self.today = today
    let weekday = calendar.component(.weekday, from: first)
    self.lead = (weekday - calendar.firstWeekday + 7) % 7
    self.dayCount = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
    let previous = calendar.date(byAdding: .month, value: -1, to: first) ?? first
    self.previousDayCount = calendar.range(of: .day, in: .month, for: previous)?.count ?? 30
    self.selectedDay = Self.dayOffset(selection, from: first, calendar)
    self.todayDay = Self.dayOffset(today, from: first, calendar)
    if let range {
      self.pickableFrom = Self.dayOffset(range.lowerBound, from: first, calendar)
      self.pickableTo = Self.dayOffset(range.upperBound, from: first, calendar)
    } else {
      self.pickableFrom = Int.min
      self.pickableTo = Int.max
    }
  }

  private static func dayOffset(_ date: Date, from first: Date, _ calendar: Calendar) -> Int {
    calendar.dateComponents([.day], from: first, to: calendar.startOfDay(for: date)).day ?? 0
  }

  /// The same selection, range and today, shown `months` later (earlier when negative).
  public func shifted(byMonths months: Int) -> CalendarMonth {
    let month = self.calendar.date(byAdding: .month, value: months, to: self.first) ?? self.first
    return CalendarMonth(month: month, selection: self.selection, range: self.range, today: self.today, calendar: self.calendar)
  }

  /// Whether the selected day is one of this month's own.
  public var containsSelection: Bool { self.selectedDay >= 0 && self.selectedDay < self.dayCount }

  /// Cell `index` (0..<42): the day number, whether it is in this month, selected, today, and can
  /// be picked (inside the range).
  @inline(__always)
  public func cell(_ index: Int) -> (number: Int, inMonth: Bool, selected: Bool, today: Bool, pickable: Bool) {
    let day = index - self.lead
    let number: Int
    if day < 0 {
      number = self.previousDayCount + day + 1
    } else if day >= self.dayCount {
      number = day - self.dayCount + 1
    } else {
      number = day + 1
    }
    return (
      number, day >= 0 && day < self.dayCount, day == self.selectedDay, day == self.todayDay,
      day >= self.pickableFrom && day <= self.pickableTo
    )
  }

  /// Midnight of the day in cell `index`.
  public func date(ofCell index: Int) -> Date {
    self.calendar.date(byAdding: .day, value: index - self.lead, to: self.first) ?? self.first
  }

  /// The month and year, "March 2026".
  public var title: String {
    self.first.formatted(.dateTime.month(.wide).year())
  }

  /// The weekday initials from the calendar's first weekday, one per column.
  public static func weekdaySymbols(_ calendar: Calendar = .current) -> [String] {
    let symbols = calendar.veryShortStandaloneWeekdaySymbols
    return (0 ..< 7).map { symbols[($0 + calendar.firstWeekday - 1) % 7] }
  }

  /// `day`'s date with the time of day of `timeOf`: what picking a day does.
  public static func combine(day: Date, timeOf: Date, calendar: Calendar = .current) -> Date? {
    var parts = calendar.dateComponents([.year, .month, .day], from: day)
    let time = calendar.dateComponents([.hour, .minute, .second], from: timeOf)
    (parts.hour, parts.minute, parts.second) = (time.hour, time.minute, time.second)
    return calendar.date(from: parts)
  }

  /// `date` kept inside `range` (unchanged for nil).
  public static func clamp(_ date: Date, to range: ClosedRange<Date>?) -> Date {
    guard let range else { return date }
    return min(max(date, range.lowerBound), range.upperBound)
  }
}
