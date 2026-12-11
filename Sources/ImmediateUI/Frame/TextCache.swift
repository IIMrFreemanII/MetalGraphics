import MetalGraphicsCore
import Foundation
import simd

/// Laid-out text kept across frames, keyed by (bytes, font, wrap width, line limit): an immediate
/// UI describes every label again every frame, and a label that did not change costs one hash
/// and one probe here instead of a shaping.
///
/// The layouts themselves are the core's `TextLayout` (lines of placed glyphs, which own arrays),
/// in one contiguous array indexed by slot; everything the passes read per frame (sizes, keys,
/// last use) is in plain columns beside it. Slots unused for `evictAfter` frames are freed.
final class TextCache {
  // Unchecked for exclusivity, as the context's columns are (see `ImmediateContext`): owned by one
  // window's thread, probed per text node per frame, and `slot` holds no access while `make` runs.
  @exclusivity(unchecked) private var table = IDTable(capacity: 512)
  @exclusivity(unchecked) private(set) var layouts = ContiguousArray<TextLayout>()
  @exclusivity(unchecked) private var sizes = Column<float2>(capacity: 512)
  /// The first line's baseline and the last's, from the layout's top (x, y).
  @exclusivity(unchecked) private var baselines = Column<float2>(capacity: 512)
  @exclusivity(unchecked) private var keys = Column<UInt64>(capacity: 512)
  @exclusivity(unchecked) private var lastFrame = Column<UInt32>(capacity: 512)
  @exclusivity(unchecked) private var free = Column<Int32>(capacity: 64)
  /// Frames a layout lives unused.
  static let evictAfter: UInt32 = 120

  @exclusivity(unchecked) private(set) var hits = 0
  @exclusivity(unchecked) private(set) var misses = 0

  deinit {
    self.table.deallocate(); self.sizes.deallocate(); self.baselines.deallocate(); self.keys.deallocate()
    self.lastFrame.deallocate(); self.free.deallocate()
  }

  /// The key of `textHash` set in `font` (by `fontKey`), wrapped at `width` (`.infinity` for none).
  @inline(__always)
  static func key(textHash: UInt64, fontKey: UInt64, width: Float, lineLimit: Int32) -> UInt64 {
    let w = width.isFinite ? UInt64(width.bitPattern) : 0xFFFF_FFFF
    return IDHash.hash(w | (UInt64(UInt32(bitPattern: lineLimit)) << 32), seed: IDHash.hash(fontKey, seed: textHash))
  }

  /// The slot of the layout for `key`, made by `make` on a miss, marked used in `frame`.
  @inline(__always)
  func slot(_ key: UInt64, frame: UInt32, make: () -> TextLayout) -> Int32 {
    let found = self.table.find(key)
    if found >= 0 {
      self.lastFrame[found] = frame
      self.hits &+= 1
      return found
    }
    self.misses &+= 1
    let layout = make()
    let slot: Int32
    if self.free.count > 0 {
      self.free.count -= 1
      slot = self.free.base[self.free.count]
      self.layouts[Int(slot)] = layout
      self.sizes[slot] = layout.size
      self.baselines[slot] = Self.baselines(of: layout)
      self.keys[slot] = key
      self.lastFrame[slot] = frame
    } else {
      slot = self.sizes.append(layout.size)
      self.baselines.append(Self.baselines(of: layout))
      self.layouts.append(layout)
      self.keys.append(key)
      self.lastFrame.append(frame)
    }
    self.table.insert(key, slot)
    return slot
  }

  @inline(__always)
  func size(_ slot: Int32) -> float2 { self.sizes[slot] }

  /// The baseline of the first line (`x`) and of the last (`y`), down from the layout's top; the
  /// height for a layout without lines.
  @inline(__always)
  func baselines(_ slot: Int32) -> float2 { self.baselines[slot] }

  private static func baselines(of layout: TextLayout) -> float2 {
    float2(layout.lines.first?.baseline ?? layout.size.y, layout.lines.last?.baseline ?? layout.size.y)
  }

  /// Keeps `slot` alive for a ghost that draws it without measuring.
  func touch(_ slot: Int32, frame: UInt32) { self.lastFrame[slot] = frame }

  /// Frees what has not been used for `evictAfter` frames. Run once in a while, not every frame.
  func evict(now frame: UInt32) {
    guard frame > Self.evictAfter else { return }
    let cutoff = frame - Self.evictAfter
    for i in 0..<self.sizes.count where self.keys.base[i] != 0 && self.lastFrame.base[i] < cutoff {
      self.table.remove(self.keys.base[i])
      self.keys.base[i] = 0
      self.layouts[i] = TextLayout()
      self.free.append(Int32(i))
    }
  }

  var liveCount: Int { self.sizes.count - self.free.count }

  func resetStats() {
    self.hits = 0
    self.misses = 0
  }
}

/// The fonts text roles resolve to in the current theme, and a key for each that the text cache
/// uses: theme roles first, then fonts registered with `ImmediateContext.font(_:)`.
struct FontTable {
  private(set) var fonts: [TextFont] = []
  private(set) var keys: [UInt64] = []
  private var registered: [TextFont] = []
  private var lookup: [TextFont: UInt8] = [:]

  /// Resolves the theme roles against `theme`, keeping registered fonts.
  mutating func resolve(_ theme: Theme) {
    self.fonts.removeAll(keepingCapacity: true)
    for raw in 0..<TextRole.themeRoles {
      self.fonts.append(TextRole(raw: raw).themeFont(in: theme)!)
    }
    self.fonts.append(contentsOf: self.registered)
    self.keys = self.fonts.map { UInt64(truncatingIfNeeded: $0.hashValue) | 1 }
  }

  /// The role for `font`, registered on first use.
  mutating func role(for font: TextFont) -> TextRole {
    if let raw = self.lookup[font] { return TextRole(raw: raw) }
    precondition(self.registered.count < 255 - Int(TextRole.themeRoles), "ImmediateUI: too many fonts registered")
    let raw = TextRole.themeRoles + UInt8(self.registered.count)
    self.registered.append(font)
    self.lookup[font] = raw
    self.fonts.append(font)
    self.keys.append(UInt64(truncatingIfNeeded: font.hashValue) | 1)
    return TextRole(raw: raw)
  }

  @inline(__always)
  func font(_ role: TextRole) -> TextFont { self.fonts[Int(role.raw)] }

  @inline(__always)
  func key(_ role: TextRole) -> UInt64 { self.keys[Int(role.raw)] }
}
