import Foundation

/// Fixed values stories draw with, so goldens never follow the wall clock.
enum StoryFixtures {
  static let now = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 28, hour: 14, minute: 30))!
  static let due = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 14, minute: 30))!
}

/// Writes Swift source into a snippet's bytes.
extension Array where Element == UInt8 {
  mutating func write(_ text: String) {
    self.append(contentsOf: text.utf8)
  }
}

/// Swift for a string literal.
func swiftString(_ value: String) -> String {
  "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}
