import Foundation
import ProfilerRuntime

/// Turns a return address into a function name.
public protocol SymbolResolving {
  func symbol(_ address: UInt64) -> String
}

/// A fixed table of names, for tests and synthetic captures.
public struct StaticSymbols: SymbolResolving {
  private let map: [UInt64: String]
  public init(_ map: [UInt64: String]) { self.map = map }
  public func symbol(_ address: UInt64) -> String {
    self.map[address] ?? "0x" + String(address, radix: 16)
  }
}

/// Resolves addresses through `/usr/bin/atos` against the images a capture recorded. Results are
/// cached; `prefetch` resolves many addresses with one `atos` run per batch.
public final class Symbolicator: SymbolResolving, @unchecked Sendable {
  private let images: [ProfilerChunk.Image]
  private var cache: [UInt64: String] = [:]
  private let lock = NSLock()

  public init(images: [ProfilerChunk.Image]) {
    self.images = images.sorted { $0.address < $1.address }
  }

  /// Resolves `addresses` in batches of at most 400 per image.
  public func prefetch(_ addresses: [UInt64]) {
    var groups: [Int: [UInt64]] = [:]
    let known = self.lock.withLock { Set(self.cache.keys) }
    for a in Set(addresses) where !known.contains(a) {
      if let i = self.imageIndex(a) { groups[i, default: []].append(a) }
    }
    for (i, list) in groups {
      let sorted = list.sorted()
      var start = 0
      while start < sorted.count {
        let batch = Array(sorted[start..<min(start + 400, sorted.count)])
        self.resolve(batch, image: self.images[i])
        start += 400
      }
    }
  }

  public func symbol(_ address: UInt64) -> String {
    if let hit = self.lock.withLock({ self.cache[address] }) { return hit }
    guard let i = self.imageIndex(address) else { return Self.hex(address) }
    self.resolve([address], image: self.images[i])
    return self.lock.withLock { self.cache[address] } ?? Self.hex(address)
  }

  static func hex(_ address: UInt64) -> String { "0x" + String(address, radix: 16) }

  /// The image holding `address`: the last one loaded at or below it, within its size (a size of
  /// 0 means unknown).
  private func imageIndex(_ address: UInt64) -> Int? {
    var lo = 0
    var hi = self.images.count
    while lo < hi {
      let mid = (lo + hi) >> 1
      if self.images[mid].address <= address { lo = mid + 1 } else { hi = mid }
    }
    guard lo > 0 else { return nil }
    let image = self.images[lo - 1]
    if image.size > 0 && address >= image.address + image.size { return nil }
    return lo - 1
  }

  private func resolve(_ addresses: [UInt64], image: ProfilerChunk.Image) {
    let lines = Self.atos(path: image.path, load: image.address, addresses: addresses)
    self.lock.withLock {
      for (k, address) in addresses.enumerated() {
        let hex = Self.hex(address)
        guard let lines, lines.count == addresses.count else {
          self.cache[address] = hex
          continue
        }
        self.cache[address] = Self.clean(lines[k], hex: hex)
      }
    }
  }

  /// Drops the " (in Image) (file:line)" tail; an output that is only the address is a miss.
  static func clean(_ line: String, hex: String) -> String {
    var text = line.trimmingCharacters(in: .whitespaces)
    if let r = text.range(of: " (in ") { text = String(text[..<r.lowerBound]) }
    if text.isEmpty || (text.hasPrefix("0x") && !text.contains(" ")) { return hex }
    return text
  }

  private static func atos(path: String, load: UInt64, addresses: [UInt64]) -> [String]? {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/atos") else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/atos")
    process.arguments = ["-o", path, "-l", "0x" + String(load, radix: 16)] + addresses.map { "0x" + String($0, radix: 16) }
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
    while lines.last == "" { lines.removeLast() }
    return lines
  }
}
