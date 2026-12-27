import Foundation
#if METAL_STAND_IN
import MetalStandIn
#else
import Metal
#endif

/// Pictures of smoke and flames on disk, so that what took long to work out is not worked out twice. They come back bit for bit, and are packed to take
/// little room. When they take more than so many bytes, those that were used longest ago go first.
///
/// `AirPacking` packs them.
public final class EffectStore: @unchecked Sendable {
  private static let mostPending = 4
  /// How long a half written file is left alone, for another process may be writing it.
  private static let abandoned: TimeInterval = 3600

  private struct Kept { var size, used: Int }

  private let folder: URL
  private let limit, spare: Int
  private let queue = DispatchQueue(label: "EffectStore")
  private let pool = VolumePool()
  private let condition = NSCondition()
  // Only while `condition` is locked.
  private var kept = [String: Kept]()
  private var total = 0
  private var uses = 0
  private var pending = [String: (volume: AirVolume, info: Data)]()
  private var full = false
  private var problem: String?
  // Only on `queue`: what was free on the disk when it was last asked, less what was written since.
  private var space = 0
  private var asked: DispatchTime?
  /// How many bytes are free on the disk, in place of asking it. For tests.
  var free: (() -> Int)?

  /// `folder` is made when it is not there. `limit` is how many bytes all files may take, `spare` how many are always left free on the disk.
  public init(_ folder: URL, limit: Int = 10_000_000_000, spare: Int = 10_000_000_000) throws {
    (self.folder, self.limit, self.spare) = (folder, limit, spare)
    let files = FileManager.default
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    var found = [(name: String, size: Int, date: Date)]()
    for url in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) {
      // Another process may take a file away meanwhile.
      guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = values.fileSize,
            let date = values.contentModificationDate else { continue }
      let name = url.deletingPathExtension().lastPathComponent
      if url.pathExtension == "part", -date.timeIntervalSinceNow > Self.abandoned { try? files.removeItem(at: url) }
      if url.pathExtension == "air", Self.isName(name) { found.append((name, size, date)) }
    }
    for file in found.sorted(by: { $0.date < $1.date }) { keep(file.name, file.size) }
  }

  /// Whether there is a picture of that name. Cheap: it is asked for every tick. A picture whose saving is still on its way counts.
  public func contains(_ name: String) -> Bool {
    check(name)
    return condition.withLock { kept[name] != nil || pending[name] != nil }
  }

  /// The picture and what was saved with it, or nil when there is none. A file that cannot be read (cut off, of another version) is deleted and counts as none.
  public func load(_ name: String, on device: any MTLDevice) throws -> (volume: AirVolume, info: Data)? {
    check(name)
    if let waiting = condition.withLock({ pending[name] }) { return waiting }
    guard let (file, header) = open(name) else { return nil }
    defer { try? file.close() }
    let packed = try file.readToEnd() ?? Data()
    guard let volume = try AirPacking.unpack(header, packed, from: pool, on: device) else {
      discard(name)
      return nil
    }
    young(name, header.size)
    return (volume, header.info)
  }

  /// Only what was saved with it, without unpacking the picture.
  public func info(_ name: String) -> Data? {
    check(name)
    if let waiting = condition.withLock({ pending[name] }) { return waiting.info }
    guard let (file, header) = open(name) else { return nil }
    try? file.close()
    young(name, header.size)
    return header.info
  }

  /// Packs and writes it in the background and returns at once, unless `mostPending` are on their way already: then it waits for one of them. A name that is
  /// there already is not written again.
  public func save(_ name: String, _ volume: AirVolume, info: Data) {
    check(name)
    condition.lock()
    defer { condition.unlock() }
    while kept[name] == nil, pending[name] == nil, pending.count >= Self.mostPending { condition.wait() }
    guard kept[name] == nil, pending[name] == nil else { return }
    pending[name] = (volume, info)
    queue.async { [self] in
      autoreleasepool { write(name, volume, info: info) }
      condition.withLock {
        pending[name] = nil
        condition.broadcast()
      }
    }
  }

  /// Waits for all that is on its way.
  public func wait() { queue.sync {} }

  /// Deletes all pictures.
  public func clear() throws {
    try queue.sync {
      for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where url.pathExtension == "air" {
        if unlink(url.path) != 0, errno != ENOENT { throw EffectError("A kept picture of smoke could not be deleted.") }
      }
      condition.withLock { (kept, total) = ([:], 0) }
    }
  }

  /// What the pictures take on disk, in bytes, and how many there are.
  public var bytes: Int { condition.withLock { total } }
  public var count: Int { condition.withLock { kept.count } }
  /// Whether the last picture was not kept because the disk is too full, and what went wrong with the last one otherwise.
  public var isFull: Bool { condition.withLock { full } }
  public var failure: String? { condition.withLock { problem } }

  // MARK: files

  private static func isName(_ name: String) -> Bool {
    let digits = UInt8(ascii: "0")...UInt8(ascii: "9"), letters = UInt8(ascii: "a")...UInt8(ascii: "z")
    return !name.isEmpty && name.utf8.allSatisfy { digits.contains($0) || letters.contains($0) || $0 == UInt8(ascii: "-") }
  }
  private func check(_ name: String) { precondition(Self.isName(name), "\"\(name)\" is not the name of a picture.") }
  private func url(_ name: String) -> URL { folder.appendingPathComponent(name + ".air", isDirectory: false) }

  /// Only while `condition` is locked.
  private func keep(_ name: String, _ size: Int) {
    uses += 1
    total += size - (kept[name]?.size ?? 0)
    kept[name] = Kept(size: size, used: uses)
  }
  private func forget(_ name: String) {
    condition.withLock { total -= kept.removeValue(forKey: name)?.size ?? 0 }
  }
  private func discard(_ name: String) {
    unlink(url(name).path)
    forget(name)
  }
  /// Dates a file now. The dates that Linux gives by itself are the same for some milliseconds, and then nobody could tell which file is older.
  private static func touch(_ url: URL) -> Bool {
    var now = timeval()
    gettimeofday(&now, nil)
    return utimes(url.path, [now, now]) == 0
  }
  /// It was used just now, which its date says to the next run.
  private func young(_ name: String, _ size: Int) {
    guard Self.touch(url(name)) else { return forget(name) }
    condition.withLock { keep(name, size) }
  }

  /// The file, read up to the packed picture; or nil when there is none that can be read.
  private func open(_ name: String) -> (FileHandle, AirPacking.Header)? {
    guard let file = try? FileHandle(forReadingFrom: url(name)) else {
      if access(url(name).path, F_OK) != 0 { forget(name) }
      return nil
    }
    do {
      if let header = try AirPacking.Header(reading: file) { return (file, header) }
      discard(name)
    } catch {
      // It may be read another time.
    }
    try? file.close()
    return nil
  }

  // MARK: writing, only on `queue`

  private func write(_ name: String, _ volume: AirVolume, info: Data) {
    do {
      let file = try AirPacking.pack(volume, info: info)
      guard file.count <= limit else { return condition.withLock { (full, problem) = (false, nil) } }
      guard hasRoom(file.count) else { return condition.withLock { (full, problem) = (true, nil) } }
      let part = folder.appendingPathComponent("\(name).\(UInt64.random(in: 0...UInt64.max)).part", isDirectory: false)
      do {
        try file.write(to: part)
        _ = Self.touch(part)
        guard rename(part.path, url(name).path) == 0 else { throw EffectError("The picture of the smoke could not be put in its place.") }
      } catch {
        unlink(part.path)
        throw error
      }
      space -= file.count
      let gone = condition.withLock { () -> [String] in
        (full, problem) = (false, nil)
        keep(name, file.count)
        var gone = [String]()
        // The one just written is the youngest and fits alone, so it stays.
        while total > limit, let oldest = kept.min(by: { $0.value.used < $1.value.used }) {
          total -= oldest.value.size
          kept[oldest.key] = nil
          gone.append(oldest.key)
        }
        return gone
      }
      for name in gone { unlink(url(name).path) }
    } catch {
      condition.withLock { (full, problem) = (false, error.localizedDescription) }
    }
  }

  private func hasRoom(_ size: Int) -> Bool {
    if let free { return free() - size >= spare }
    let now = DispatchTime.now()
    // Asking is slow.
    if asked.map({ now.uptimeNanoseconds - $0.uptimeNanoseconds >= 1_000_000_000 }) ?? true {
#if canImport(Darwin)
      var place = folder
      place.removeAllCachedResourceValues()
      let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
      // Some disks say 0 to the first question.
      space = values?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? Int($0) : nil } ?? values?.volumeAvailableCapacity ?? .max
#else
      space = ((try? FileManager.default.attributesOfFileSystem(forPath: folder.path))?[.systemFreeSize] as? NSNumber)?.intValue ?? .max
#endif
      asked = now
    }
    return space - size >= spare
  }
}
