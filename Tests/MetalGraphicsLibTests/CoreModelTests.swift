import Foundation
import XCTest
@testable import MetalGraphicsCore

/// The UI-free models both UIs share: HSB colour math and the calendar's month grid.
final class CoreModelTests: XCTestCase {
  // MARK: HSBColor

  func testHSBRoundTripsColours() {
    let colours: [float4] = [
      float4(1, 0, 0, 1), float4(0, 1, 0, 1), float4(0, 0, 1, 1), float4(0.2, 0.4, 0.8, 1), float4(0.9, 0.7, 0.1, 1),
      float4(1, 1, 1, 1), float4(0.5, 0.5, 0.5, 1),
    ]
    for colour in colours {
      let back = HSBColor(rgb: colour).rgb(alpha: colour.w)
      for channel in 0..<4 { XCTAssertEqual(back[channel], colour[channel], accuracy: 0.0001, "\(colour)") }
    }
  }

  func testHSBOfPrimaries() {
    XCTAssertEqual(HSBColor(rgb: float4(1, 0, 0, 1)), HSBColor(hue: 0, saturation: 1, brightness: 1))
    XCTAssertEqual(HSBColor(rgb: float4(0, 1, 0, 1)).hue, 1.0 / 3, accuracy: 0.0001)
    XCTAssertEqual(HSBColor(rgb: float4(0, 0, 1, 1)).hue, 2.0 / 3, accuracy: 0.0001)
    let grey = HSBColor(rgb: float4(0.5, 0.5, 0.5, 1))
    XCTAssertEqual(grey.saturation, 0)
    XCTAssertEqual(grey.brightness, 0.5)
    XCTAssertEqual(HSBColor(rgb: float4(0, 0, 0, 1)).saturation, 0, "black has no saturation, not a division by zero")
  }

  func testHSBKeepsAlphaApartAndWrapsHue() {
    let colour = HSBColor(hue: 1.25, saturation: 1, brightness: 1).rgb(alpha: 0.3)
    XCTAssertEqual(colour.w, 0.3)
    XCTAssertEqual(colour, HSBColor(hue: 0.25, saturation: 1, brightness: 1).rgb(alpha: 0.3))
  }

  func testSwatchesAreFourRowsOfTwelve() {
    XCTAssertEqual(ColorSwatches.standard.count, 4)
    XCTAssertTrue(ColorSwatches.standard.allSatisfy { $0.count == 12 })
    XCTAssertEqual(ColorSwatches.standard[3][0], float4(1, 1, 1, 1))
    XCTAssertEqual(ColorSwatches.standard[3][11], float4(0, 0, 0, 1))
  }

  // MARK: CalendarMonth

  private var calendar: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    c.firstWeekday = 1
    return c
  }

  private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    self.calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
  }

  private func month(_ y: Int, _ m: Int, selection: Date? = nil, range: ClosedRange<Date>? = nil, today: Date? = nil) -> CalendarMonth {
    CalendarMonth(
      month: self.date(y, m, 14), selection: selection ?? self.date(y, m, 14), range: range, today: today ?? self.date(2030, 1, 1),
      calendar: self.calendar
    )
  }

  func testMarch2026StartsOnASundayAndFeb2026HasTwentyEightDays() {
    // March 1, 2026 is a Sunday: no lead with Sunday first.
    let march = self.month(2026, 3)
    XCTAssertEqual(march.lead, 0)
    XCTAssertEqual(march.dayCount, 31)
    XCTAssertEqual(march.previousDayCount, 28)
    XCTAssertEqual(march.first, self.date(2026, 3, 1))
    XCTAssertEqual(march.cell(0).number, 1)
    XCTAssertTrue(march.cell(0).inMonth)
    XCTAssertEqual(march.cell(31).number, 1, "the grid runs on into April")
    XCTAssertFalse(march.cell(31).inMonth)
    XCTAssertEqual(march.cell(41).number, 11)
  }

  func testLeadFollowsTheFirstWeekday() {
    var monday = self.calendar
    monday.firstWeekday = 2
    // April 1, 2026 is a Wednesday: 3 days of March before it with Sunday first, 2 with Monday first.
    XCTAssertEqual(self.month(2026, 4).lead, 3)
    let m = CalendarMonth(month: self.date(2026, 4, 1), selection: self.date(2026, 4, 1), range: nil, today: self.date(2030, 1, 1), calendar: monday)
    XCTAssertEqual(m.lead, 2)
    XCTAssertEqual(m.cell(0).number, 30, "March 30")
    XCTAssertFalse(m.cell(0).inMonth)
    XCTAssertEqual(m.cell(2).number, 1)
    XCTAssertEqual(CalendarMonth.weekdaySymbols(monday).first, monday.veryShortStandaloneWeekdaySymbols[1])
    XCTAssertEqual(CalendarMonth.weekdaySymbols(self.calendar).first, self.calendar.veryShortStandaloneWeekdaySymbols[0])
    XCTAssertEqual(CalendarMonth.weekdaySymbols(monday).count, 7)
  }

  func testLeapFebruaryAndTheYearEdge() {
    XCTAssertEqual(self.month(2024, 2).dayCount, 29)
    XCTAssertEqual(self.month(2025, 2).dayCount, 28)
    let january = self.month(2026, 1)
    XCTAssertEqual(january.previousDayCount, 31, "December")
    let december = january.shifted(byMonths: -1)
    XCTAssertEqual(december.first, self.date(2025, 12, 1))
    XCTAssertEqual(december.shifted(byMonths: 1).first, self.date(2026, 1, 1))
    XCTAssertEqual(december.shifted(byMonths: 14).first, self.date(2027, 2, 1))
  }

  func testSelectedAndTodayAreMarked() {
    let m = self.month(2026, 3, selection: self.date(2026, 3, 15, 23, 59), today: self.date(2026, 3, 20, 8))
    let selected = (0..<42).filter { m.cell($0).selected }
    XCTAssertEqual(selected, [14], "the 15th, whatever the time of day")
    XCTAssertEqual((0..<42).filter { m.cell($0).today }, [19])
    // A selection in another month marks nothing here and does not "contain" it.
    let other = self.month(2026, 3, selection: self.date(2026, 5, 2))
    XCTAssertFalse(other.containsSelection)
    XCTAssertTrue(m.containsSelection)
  }

  func testRangeEdgesIncludeTheirOwnDays() {
    // From March 10 at noon to March 20 at 03:00: both days are pickable.
    let range = self.date(2026, 3, 10, 12)...self.date(2026, 3, 20, 3)
    let m = self.month(2026, 3, range: range)
    XCTAssertFalse(m.cell(8).pickable, "the 9th")
    XCTAssertTrue(m.cell(9).pickable, "the 10th, though the range starts at noon")
    XCTAssertTrue(m.cell(19).pickable, "the 20th")
    XCTAssertFalse(m.cell(20).pickable, "the 21st")
    XCTAssertTrue(self.month(2026, 3).cell(0).pickable, "no range: every day")
    // A range wholly before the month leaves nothing pickable in it.
    let past = self.month(2026, 3, range: self.date(2025, 1, 1)...self.date(2025, 2, 1))
    XCTAssertTrue((0..<42).allSatisfy { !past.cell($0).pickable })
  }

  func testDateOfCellMatchesItsNumber() {
    let m = self.month(2026, 3)
    for index in [0, 5, 30, 31, 41] {
      XCTAssertEqual(self.calendar.component(.day, from: m.date(ofCell: index)), m.cell(index).number)
    }
    XCTAssertEqual(m.date(ofCell: 14), self.date(2026, 3, 15))
    XCTAssertEqual(m.title.isEmpty, false)
  }

  func testCombineKeepsTheTimeAndClampStaysInRange() {
    let combined = CalendarMonth.combine(day: self.date(2026, 4, 2), timeOf: self.date(2026, 3, 15, 10, 30), calendar: self.calendar)
    XCTAssertEqual(combined, self.date(2026, 4, 2, 10, 30))
    let range = self.date(2026, 3, 10)...self.date(2026, 3, 20)
    XCTAssertEqual(CalendarMonth.clamp(self.date(2026, 3, 1), to: range), range.lowerBound)
    XCTAssertEqual(CalendarMonth.clamp(self.date(2026, 4, 1), to: range), range.upperBound)
    XCTAssertEqual(CalendarMonth.clamp(self.date(2026, 3, 12), to: range), self.date(2026, 3, 12))
    XCTAssertEqual(CalendarMonth.clamp(self.date(2026, 3, 12), to: nil), self.date(2026, 3, 12))
  }
}
