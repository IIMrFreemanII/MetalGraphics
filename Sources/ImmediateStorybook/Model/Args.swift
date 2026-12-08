import Foundation
import MetalGraphicsCore

/// A story's args: one `ArgValue` per arg of its component, by the arg's index in the
/// component, and the texts the text args hold. A story reads and writes them by index
/// (`args[bool: 1]`); the Controls panel edits the same storage.
struct StoryArgs: Equatable {
  var values: [ArgValue]
  var texts: [String]

  subscript(text i: Int) -> String {
    get { self.texts[Int(self.values[i].slot)] }
    set { self.texts[Int(self.values[i].slot)] = newValue }
  }

  subscript(bool i: Int) -> Bool {
    get { self.values[i].number != 0 }
    set { self.values[i].number = newValue ? 1 : 0 }
  }

  subscript(number i: Int) -> Double {
    get { self.values[i].number }
    set { self.values[i].number = newValue }
  }

  subscript(float i: Int) -> Float {
    get { Float(self.values[i].number) }
    set { self.values[i].number = Double(newValue) }
  }

  /// The index of the chosen option among the arg's options.
  subscript(option i: Int) -> Int {
    get { Int(self.values[i].number) }
    set { self.values[i].number = Double(newValue) }
  }

  subscript(date i: Int) -> Date {
    get { Date(timeIntervalSinceReferenceDate: self.values[i].number) }
    set { self.values[i].number = newValue.timeIntervalSinceReferenceDate }
  }

  subscript(color i: Int) -> float4 {
    get { self.values[i].color }
    set { self.values[i].color = newValue }
  }

  /// A `.lines` arg's items: what the commas separate, trimmed.
  func lines(_ i: Int) -> [String] {
    self[text: i].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }
}
