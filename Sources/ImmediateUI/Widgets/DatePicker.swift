import Foundation
import MetalGraphicsCore
import simd

/// What a calendar keeps across frames, by id, as plain values: the month it shows (the first of
/// it, as seconds since the reference date, 0 before the first frame) and the selection it last
/// saw, so a selection moved from elsewhere brings its month into view.
struct CalendarState: BitwiseCopyable {
  var shown: Double = 0
  var lastSelection: Double = 0
}

/// What a calendar's cached month was built from: when it changes, the month is rebuilt.
struct CalendarKey: Equatable {
  var shown: Double = 0
  var selection: Double = 0
  var lower: Double = 0
  var upper: Double = 0
  var hasRange = false
  /// The hour of the day it is "today" in: the grid is rebuilt when the day may have changed.
  var today = 0
}

/// The date widgets' side cache, by id: what is not plain values. A calendar's `CalendarMonth`, its
/// month title and weekday symbols, rebuilt only when the month, selection or range changes; a
/// date's pill titles, ISO string and hour and minute, rebuilt only when the date changes. A
/// steady frame reads them and builds no string.
final class DateCache {
  final class Entry {
    var touched: UInt32 = 0
    // A calendar.
    var key = CalendarKey()
    var month: CalendarMonth?
    var title = ""
    var weekdays: [String] = []
    // A date's text.
    var stamp = Double.nan
    var dateTitle = ""
    var timeTitle = ""
    var iso = ""
    var hour = 0
    var minute = 0

    /// Rebuilds the text for `date` when it is not the one the strings are for.
    func refresh(_ date: Date) {
      let interval = date.timeIntervalSinceReferenceDate
      guard interval != self.stamp else { return }
      self.stamp = interval
      self.dateTitle = date.formatted(date: .abbreviated, time: .omitted)
      self.timeTitle = date.formatted(date: .omitted, time: .shortened)
      let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
      self.hour = parts.hour ?? 0
      self.minute = parts.minute ?? 0
      self.iso = String(format: "%04d-%02d-%02dT%02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, self.hour, self.minute)
    }
  }

  private var entries: [UInt64: Entry] = [:]

  func entry(for id: UInt64, frame: UInt32) -> Entry {
    if let entry = self.entries[id] {
      entry.touched = frame
      return entry
    }
    let entry = Entry()
    entry.touched = frame
    self.entries[id] = entry
    return entry
  }

  func evict(before frame: UInt32) {
    self.entries = self.entries.filter { $0.value.touched >= frame }
  }
}

/// Sizes of the calendar and the date pills: the retained `CalendarView`'s and `PopupFace`'s.
enum DateMetrics {
  /// `CalendarView.cellSize`, and the weekday row's height.
  static let cell = float2(32, 28)
  static let weekdayHeight: Float = 18
  /// The selected day's circle: the cell's height less 2.
  static let circle: Float = 26
  /// `PopupFace.inset` and radius.
  static let pillPadding = float2(8, 3)
  static let pillRadius: Float = 6
  /// `TimePanel.width`.
  static let timeWidth: Float = 180
  static let titleSize: Float = 14
}

extension ImmediateContext {
  /// Which parts of a date a `datePicker` edits. `DatePicker.Components`, immediate.
  public struct DatePickerComponents: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let date = DatePickerComponents(rawValue: 1 << 0)
    public static let hourAndMinute = DatePickerComponents(rawValue: 1 << 1)
  }

  /// How a `datePicker` shows its date. `DatePickerStyle`, immediate.
  public enum DatePickerStyle: Sendable {
    /// A pill with the date and one with the time, each opening a popover to change it.
    case compact
    /// A month calendar under the label, and the time pill below it.
    case graphical
  }

  // MARK: Date picker

  /// A date and time: a label with a pill for the date (opening a `calendar`) and one for the
  /// time (opening a `timePanel`), or, graphical, the calendar inline. A day or time outside
  /// `range` cannot be picked; picking a day keeps the time of day and changing the time keeps
  /// the day. Found by `label`; its value is the date as `yyyy-MM-dd'T'HH:mm`. True on the frame
  /// `date` changes. `today` is the day the calendars mark as today (nil: the real one), for a
  /// page that shows a fixed date. `DatePicker`'s immediate counterpart.
  ///
  ///     ui.datePicker("Due", date: &due, in: today...end)
  @discardableResult
  public func datePicker(
    _ label: ImText, date: inout Date, in range: ClosedRange<Date>? = nil,
    components: DatePickerComponents = [.date, .hourAndMinute], style datePickerStyle: DatePickerStyle = .compact,
    today: Date? = nil, _ style: Style = .none
  ) -> Bool {
    let id = self.id(label)
    let disabled = style.flags.contains(.disabled)
    let entry = self.dateCache.entry(for: id, frame: self.frame)
    entry.refresh(date)
    let row = self.interact(id, disabled: disabled)
    var new = date
    let showDate = components.contains(.date), showTime = components.contains(.hourAndMinute)
    let meta = self.nodes.metas.append(
      NodeMeta(label: self.automationLabel(label, style), role: .button, text: ImText(entry.iso))
    )
    self.idStack.append(id)
    switch datePickerStyle {
    case .compact:
      self.open(.hstack, Self.fillWidth(style), id: id, spacing: ControlMetrics.labelSpacing, flags: .interactive, interact: row.slot, meta: meta)
      if !label.isEmpty { self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style()) }
      self.spacer()
      self.open(.hstack, Style(), spacing: self.theme.spacing.sm)
      if showDate { self.datePill(showDate: true, entry: entry, label: label, range: range, today: today, date: &new, disabled: disabled) }
      if showTime { self.datePill(showDate: false, entry: entry, label: label, range: range, today: today, date: &new, disabled: disabled) }
      self.close()
      self.close()
    case .graphical:
      self.open(.vstack, Self.fillWidth(style), id: id, spacing: self.theme.spacing.sm, align: float2(0, 0), flags: .interactive, interact: row.slot, meta: meta)
      if !label.isEmpty { self.appendText(label, role: .body, color: .label, lineLimit: 1, style: Style()) }
      if showDate { self.calendar("calendar", date: &new, in: range, today: today) }
      if showTime {
        self.open(.hstack, Style().frame(maxWidth: .infinity), spacing: ControlMetrics.labelSpacing)
        self.appendText("Time", role: .body, color: .secondaryLabel, lineLimit: 1, style: Style())
        self.spacer()
        self.datePill(showDate: false, entry: entry, label: label, range: range, today: today, date: &new, disabled: disabled)
        self.close()
      }
      self.close()
    }
    self.idStack.count -= 1
    new = CalendarMonth.clamp(new, to: range)
    guard !disabled, new != date else { return false }
    date = new
    return true
  }

  /// A pill with the date's or the time's title that opens its popover: the calendar, or the time
  /// panel. A day picked in a compact date picker's calendar closes it.
  private func datePill(
    showDate: Bool, entry: DateCache.Entry, label: ImText, range: ClosedRange<Date>?, today: Date?, date: inout Date, disabled: Bool
  ) {
    let pillID = self.id(showDate ? 3 : 4)
    let state = self.interact(pillID, disabled: disabled)
    let focused = !disabled && self.focusable(pillID, take: state.pressed)
    var clicked = state.clicked
    if focused, self.takeKey(.space) || self.takeKey(.return) { clicked = true }
    let slot = self.toggles.slot(for: self.id(showDate ? 1 : 2), frame: self.frame)
    if clicked {
      self.toggles.values[slot].toggle()
      self.wantsFrame = true
    }
    var isOpen = self.toggles.values[slot]

    var face = Style()
      .padding(horizontal: DateMetrics.pillPadding.x, vertical: DateMetrics.pillPadding.y)
      .background(state.pressed ? .selection : .controlButton)
      .border(focused ? .focusRing : .border, width: focused ? 2 : 0.5)
      .cornerRadius(DateMetrics.pillRadius)
    if disabled { face.flags.insert(.disabled) }
    let name: ImText = label.isEmpty ? (showDate ? "Date" : "Time") : (showDate ? "\(label) date" : "\(label) time")
    let meta = self.nodes.metas.append(NodeMeta(label: name, role: .button))
    self.open(.zstack, face, id: pillID, flags: .interactive, interact: state.slot, meta: meta)
    self.appendText(ImText(showDate ? entry.dateTitle : entry.timeTitle), role: .body, color: .label, lineLimit: 1, style: Style())
    self.close()

    if isOpen {
      self.popover(showDate ? "date" : "time", isPresented: true, onDismiss: { isOpen = false }, content: {
        if showDate {
          if self.calendar("calendar", date: &date, in: range, today: today) { isOpen = false }
        } else {
          self.timePanel("time", date: &date)
        }
      })
    }
    self.toggles.values[slot] = isOpen
  }

  // MARK: Calendar

  /// A month of days to pick one from: a title with ‹ › to change the month, the weekdays and a
  /// 6 × 7 grid. The selected day is on an accent circle, today in the accent, days of other
  /// months and days outside `range` faded (those cannot be picked). Picking a day keeps the
  /// selection's time of day. A day is found by its number (`Previous month 30`, `Next month 2`
  /// for those of the neighbouring months). True on the frame `date` changes. `CalendarView`'s
  /// immediate counterpart.
  ///
  ///     ui.calendar("start", date: &start, in: today...end)
  @discardableResult
  public func calendar(_ id: ImText, date: inout Date, in range: ClosedRange<Date>? = nil, today: Date? = nil) -> Bool {
    let key = self.id(id)
    let slot = self.calendars.slot(for: key, frame: self.frame)
    let entry = self.dateCache.entry(for: key, frame: self.frame)
    entry.refresh(date)
    var state = self.calendars.values[slot]
    let selection = date.timeIntervalSinceReferenceDate
    let todayDate = today ?? Date()
    let wanted = CalendarKey(
      shown: state.shown, selection: selection, lower: range?.lowerBound.timeIntervalSinceReferenceDate ?? 0,
      upper: range?.upperBound.timeIntervalSinceReferenceDate ?? 0, hasRange: range != nil,
      today: Int(todayDate.timeIntervalSinceReferenceDate / 3600)
    )
    if entry.month == nil || entry.key != wanted {
      let selectionMoved = state.shown == 0 || selection != state.lastSelection
      var month = CalendarMonth(
        month: state.shown == 0 ? date : Date(timeIntervalSinceReferenceDate: state.shown), selection: date, range: range, today: todayDate
      )
      // A selection from elsewhere brings its month into view; a month browsed to stays.
      if selectionMoved, !month.containsSelection {
        month = CalendarMonth(month: date, selection: date, range: range, today: todayDate)
      }
      state.shown = month.first.timeIntervalSinceReferenceDate
      state.lastSelection = selection
      self.setMonth(month, in: entry, wanted: wanted, shown: state.shown)
    }

    var picked = -1
    var shift = 0
    self.idStack.append(key)
    let meta = self.nodes.metas.append(NodeMeta(label: id, role: .group, value: Float(entry.month?.selectedDay ?? 0)))
    self.open(.vstack, Style().spacing(ControlMetrics.labelSpacing * 0.5), align: float2(0, 0), meta: meta)
    // The title and the month buttons.
    self.open(.hstack, Style().spacing(10).padding(top: 0, leading: 6, bottom: 0, trailing: 0).frame(maxWidth: .infinity), align: float2(0, 0.5))
    if self.calendarTitleRole == nil {
      self.calendarTitleRole = self.font(.system(size: DateMetrics.titleSize, weight: .medium))
    }
    self.appendText(ImText(entry.title), role: self.calendarTitleRole ?? .body, color: .label, lineLimit: 1, style: Style())
    self.spacer()
    if self.monthButton(.chevronLeft, "Previous Month", salt: 1) { shift = -1 }
    if self.monthButton(.chevronRight, "Next Month", salt: 2) { shift = 1 }
    self.close()
    // The weekdays.
    self.open(.hstack, Style(), align: float2(0, 0.5))
    for column in 0..<CalendarMonth.columns {
      self.open(.zstack, Style().frame(width: DateMetrics.cell.x, height: DateMetrics.weekdayHeight))
      self.appendText(ImText(entry.weekdays[column]), role: .body, color: .secondaryLabel, lineLimit: 1, style: Style())
      self.close()
    }
    self.close()
    // The days.
    if let month = entry.month {
      self.open(.vstack, Style(), align: float2(0, 0))
      for row in 0..<CalendarMonth.rows {
        self.open(.hstack, Style(), align: float2(0, 0.5))
        for column in 0..<CalendarMonth.columns {
          let index = row * CalendarMonth.columns + column
          if self.dayCell(index, month) { picked = index }
        }
        self.close()
      }
      self.close()
    }
    self.close()
    self.idStack.count -= 1

    var changed = false
    if shift != 0, let month = entry.month {
      let shifted = month.shifted(byMonths: shift)
      state.shown = shifted.first.timeIntervalSinceReferenceDate
      var next = wanted
      next.shown = state.shown
      self.setMonth(shifted, in: entry, wanted: next, shown: state.shown)
      self.wantsFrame = true
    }
    if picked >= 0, let month = entry.month, let day = CalendarMonth.combine(day: month.date(ofCell: picked), timeOf: date, calendar: month.calendar) {
      let new = CalendarMonth.clamp(day, to: range)
      if new != date {
        date = new
        changed = true
      }
    }
    self.calendars.values[slot] = state
    return changed
  }

  private func setMonth(_ month: CalendarMonth, in entry: DateCache.Entry, wanted: CalendarKey, shown: Double) {
    entry.month = month
    entry.title = month.title
    if entry.weekdays.isEmpty { entry.weekdays = CalendarMonth.weekdaySymbols(month.calendar) }
    var key = wanted
    key.shown = shown
    entry.key = key
  }

  /// A chevron button of the calendar's header. True when clicked.
  private func monthButton(_ icon: ThemeIcon, _ name: ImText, salt: UInt64) -> Bool {
    let id = self.id(salt)
    let state = self.interact(id)
    let meta = self.nodes.metas.append(NodeMeta(label: name, role: .button))
    self.open(.zstack, Style().padding(4).cornerRadius(4).background(state.pressed ? .fillPressed : (state.hovered ? .fillHover : .clear)), id: id, flags: .interactive, interact: state.slot, meta: meta)
    self.icon(icon, size: 10, color: .secondaryLabel)
    self.close()
    return state.clicked
  }

  /// One day of the grid: its number, on an accent circle when selected, in the accent when it is
  /// today, faded outside the month or the range. True when it is clicked and can be picked.
  private func dayCell(_ index: Int, _ month: CalendarMonth) -> Bool {
    let cell = month.cell(index)
    let id = self.id(UInt64(index) &+ 0xDA)
    let state = self.interact(id, disabled: !cell.pickable)
    let number: ImText = "\(cell.number)"
    let label: ImText = cell.inMonth ? number : (index < month.lead ? "Previous month \(cell.number)" : "Next month \(cell.number)")
    let ink: float4 = cell.selected ? .accentForeground
      : !cell.pickable ? float4.label.withAlpha(0.2)
      : cell.today ? .accent
      : cell.inMonth ? .label : float4.label.withAlpha(0.35)
    var style = Style().frame(width: DateMetrics.cell.x, height: DateMetrics.cell.y)
    if !cell.pickable { style.flags.insert(.disabled) }
    let meta = self.nodes.metas.append(NodeMeta(label: label, role: .button, value: cell.selected ? 1 : 0))
    self.open(.zstack, style, id: id, flags: cell.selected ? [.interactive, .selected] : .interactive, interact: state.slot, meta: meta)
    if cell.selected {
      self.append(.shape, Style().frame(width: DateMetrics.circle, height: DateMetrics.circle).background(.accent).capsule())
    }
    self.appendText(number, role: .body, color: ink, lineLimit: 1, style: Style())
    self.close()
    return state.clicked && cell.pickable
  }

  // MARK: Time panel

  /// What a compact date picker's time pill opens: hour and minute steppers. Changing one keeps
  /// the day. `TimePanel`'s immediate counterpart. True on the frame `date` changes.
  ///
  ///     ui.timePanel("due time", date: &due)
  @discardableResult
  public func timePanel(_ id: ImText, date: inout Date) -> Bool {
    let key = self.id(id)
    let entry = self.dateCache.entry(for: key, frame: self.frame)
    entry.refresh(date)
    var hour = entry.hour, minute = entry.minute
    self.idStack.append(key)
    self.open(.vstack, Style().frame(width: DateMetrics.timeWidth).spacing(10), align: float2(0, 0))
    let hourChanged = self.stepper("Hour", value: &hour, in: 0...23)
    let minuteChanged = self.stepper("Minute", value: &minute, in: 0...59)
    self.close()
    self.idStack.count -= 1
    guard hourChanged || minuteChanged else { return false }
    let calendar = Calendar.current
    var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    parts.hour = hour
    parts.minute = minute
    parts.second = 0
    guard let new = calendar.date(from: parts), new != date else { return false }
    date = new
    return true
  }
}
