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

/// Resolves addresses through `/usr/bin/atos`. While the recorded process still runs it asks that
/// process (`atos -p`), which names system frames from the dyld shared cache's own symbols; the
/// libraries' paths on disk carry only their exported ones, so a private function there
/// (`thread_start`, `_pthread_start`) would read as the exported one before it. Otherwise, or
/// when the process refuses (a release build without task access), it resolves each address
/// against the image a capture recorded it in. Results are cached; `prefetch` resolves many
/// addresses with one `atos` run per batch.
public final class Symbolicator: SymbolResolving, @unchecked Sendable {
  private let images: [ProfilerChunk.Image]
  private var cache: [UInt64: String] = [:]
  private let lock = NSLock()
  /// The recorded process's id, from the capture.
  private let process: Int32?
  /// Whether `process` runs one of `images` as its executable: decided once, so a reused pid of
  /// another program is never asked.
  private var processIsRecorded: Bool?

  public init(images: [ProfilerChunk.Image], process: Int32? = nil) {
    self.images = images.sorted { $0.address < $1.address }
    self.process = process
  }

  /// The recorded process, if it is still running.
  private func liveProcess() -> Int32? {
    guard let pid = self.process, pid > 0, kill(pid, 0) == 0 else { return nil }
    let recorded = self.lock.withLock { self.processIsRecorded } ?? {
      var buffer = [CChar](repeating: 0, count: 4096)
      var matches = false
      if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
        let path = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
        let name = (path as NSString).lastPathComponent
        // Resolve only the images with the executable's name, not all of them.
        matches = self.images.contains {
          ($0.path as NSString).lastPathComponent == name
            && URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == path
        }
      }
      self.lock.withLock { self.processIsRecorded = matches }
      return matches
    }()
    return recorded ? pid : nil
  }

  /// Resolves `addresses` in batches of at most 400: through the live process when it runs, else
  /// (and for whatever it could not answer) per image.
  public func prefetch(_ addresses: [UInt64]) {
    let known = self.lock.withLock { Set(self.cache.keys) }
    var wanted = Set(addresses).subtracting(known).sorted()
    if let pid = self.liveProcess() {
      var left: [UInt64] = []
      var start = 0
      while start < wanted.count {
        let batch = Array(wanted[start..<min(start + 400, wanted.count)])
        if let lines = Self.atos(["-p", String(pid)], addresses: batch), lines.count == batch.count {
          self.store(batch, lines: lines)
        } else {
          left += batch
        }
        start += 400
      }
      wanted = left
    }
    var groups: [Int: [UInt64]] = [:]
    var outside: [UInt64] = []
    for a in wanted {
      if let i = self.imageIndex(a) { groups[i, default: []].append(a) } else { outside.append(a) }
    }
    // An address in no recorded image is named by its hex, and remembered as such, so asking again
    // finds it resolved rather than trying (and reporting progress) forever.
    if !outside.isEmpty {
      self.lock.withLock { for a in outside { self.cache[a] = Self.hex(a) } }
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

  /// The name of `address` if it is already resolved; never runs `atos`.
  public func cachedSymbol(_ address: UInt64) -> String? {
    self.lock.withLock { self.cache[address] }
  }

  /// A resolver that only reads what is already resolved (an address not yet resolved reads as its
  /// hex), for drawing and anything else that must not wait for `atos`. `prefetch` fills it.
  public var cacheOnly: SymbolResolving { CachedSymbols(symbolicator: self) }

  /// Of `addresses`, those not resolved yet.
  public func unresolved(_ addresses: Set<UInt64>) -> [UInt64] {
    self.lock.withLock { addresses.filter { self.cache[$0] == nil } }
  }

  public func symbol(_ address: UInt64) -> String {
    if let hit = self.lock.withLock({ self.cache[address] }) { return hit }
    if let pid = self.liveProcess(), let lines = Self.atos(["-p", String(pid)], addresses: [address]), lines.count == 1 {
      self.store([address], lines: lines)
      return self.lock.withLock { self.cache[address] } ?? Self.hex(address)
    }
    guard let i = self.imageIndex(address) else { return Self.hex(address) }
    self.resolve([address], image: self.images[i])
    return self.lock.withLock { self.cache[address] } ?? Self.hex(address)
  }

  static func hex(_ address: UInt64) -> String { "0x" + String(address, radix: 16) }

  private struct CachedSymbols: SymbolResolving {
    let symbolicator: Symbolicator
    func symbol(_ address: UInt64) -> String { self.symbolicator.cachedSymbol(address) ?? Symbolicator.hex(address) }
  }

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
    // On disk a shared-cache dylib keeps only its exported symbols, so a private kernel trap
    // (`mach_msg2_trap`, a semaphore wait, `io_connect_method`'s trap) would take the nearest
    // export's name (`mach_timebase_info_trap`, `host_request_notification`...). Say what it is.
    if Self.isKernelImage(image.path) {
      self.store(addresses, lines: addresses.map { _ in Self.kernelTrap })
      return
    }
    let lines = Self.atos(["-o", image.path, "-l", "0x" + String(image.address, radix: 16)], addresses: addresses)
    self.store(addresses, lines: lines)
  }

  /// Caches `atos`'s answer for `addresses`, one line each; no answer (or a miscount) names them
  /// by their hex.
  private func store(_ addresses: [UInt64], lines: [String]?) {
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

  /// What an address in `libsystem_kernel` is called when it is resolved offline.
  public static let kernelTrap = "kernel trap (libsystem_kernel)"

  /// Whether `path` is the kernel's system-call stubs, whose offline names are unreliable.
  static func isKernelImage(_ path: String) -> Bool {
    path.hasSuffix("/libsystem_kernel.dylib") || path == "libsystem_kernel.dylib"
  }

  /// Drops the " (in Image) (file:line)" tail; an output that is only the address is a miss.
  static func clean(_ line: String, hex: String) -> String {
    var text = line.trimmingCharacters(in: .whitespaces)
    if let r = text.range(of: " (in ") { text = String(text[..<r.lowerBound]) }
    if text.isEmpty || (text.hasPrefix("0x") && !text.contains(" ")) { return hex }
    return text
  }

  private static func atos(_ arguments: [String], addresses: [UInt64]) -> [String]? {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/atos") else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/atos")
    process.arguments = arguments + addresses.map { "0x" + String($0, radix: 16) }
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
