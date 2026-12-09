import AppKit
import MetalGraphicsCore
import simd

/// An image loaded into a context: a slot of its image table. Load once (`loadImage`), keep the
/// handle, draw it every frame with `image(_:)`; a frame then does no lookup at all.
public struct ImageHandle: Hashable, Sendable, BitwiseCopyable {
  @usableFromInline let raw: Int32
  @inlinable init(raw: Int32) { self.raw = raw }
  /// Draws nothing: what a name that is neither an SVG nor a bitmap loads as.
  public static let missing = ImageHandle(raw: -1)
}

/// How an image takes the space it is given.
public enum ImageMode: UInt8, Sendable, BitwiseCopyable {
  /// Its own size (unless a frame says otherwise), drawn fitted inside its rect, never distorted.
  case natural
  /// As much space as it is offered, drawn over all of it.
  case stretch
  /// The width it is offered, the height its proportions give; drawn whole.
  case fit
  /// All the space it is offered, drawn covering it, centred and cut to its rect.
  case fill
}

/// Bitmaps and SVGs loaded once, by slot. Theme icons take a slot the first time one is drawn;
/// app images when loaded. Loading allocates (once); drawing reads a slot.
@usableFromInline
struct ImageTable {
  enum Entry {
    case bitmap(BitmapTexture)
    case svg(SVGIcon)
  }

  var entries: [Entry] = []
  var naturals: [float2] = []
  var icons: [ThemeIcon: Int32] = [:]
  var names: [String: Int32] = [:]
  var sources: [String: Int32] = [:]

  init() {}

  mutating func add(_ entry: Entry) -> Int32 {
    self.entries.append(entry)
    switch entry {
    case .bitmap(let texture): self.naturals.append(texture.pointSize)
    case .svg(let icon): self.naturals.append(icon.naturalSize)
    }
    return Int32(self.entries.count - 1)
  }

  mutating func slot(for icon: ThemeIcon) -> Int32 {
    if let slot = self.icons[icon] { return slot }
    let slot = SVGIcon.source(icon.svg).map { self.add(.svg($0)) } ?? -1
    self.icons[icon] = slot
    return slot
  }
}

extension ImmediateContext {
  /// The SVG or bitmap named `name` in `bundle` (the main bundle when nil), as the retained
  /// `Image(_:bundle:)` finds it: an SVG first, then an image asset or file. Loaded once per name.
  public func loadImage(named name: String, bundle: Bundle? = nil) -> ImageHandle {
    if let slot = self.images.names[name] { return ImageHandle(raw: slot) }
    let bundle = bundle ?? .main
    var slot: Int32 = -1
    if let icon = SVGIcon.named(name, bundle: bundle) {
      slot = self.images.add(.svg(icon))
    } else if let texture = ImageManager.shared.texture(named: name, bundle: bundle) {
      slot = self.images.add(.bitmap(texture))
    }
    self.images.names[name] = slot
    return ImageHandle(raw: slot)
  }

  /// An SVG from its markup. Loaded once per markup.
  public func loadImage(svg source: String) -> ImageHandle {
    if let slot = self.images.sources[source] { return ImageHandle(raw: slot) }
    let slot = SVGIcon.source(source).map { self.images.add(.svg($0)) } ?? -1
    self.images.sources[source] = slot
    return ImageHandle(raw: slot)
  }

  /// A bitmap from an `NSImage`. Each call loads it again: call once and keep the handle.
  public func loadImage(nsImage: NSImage) -> ImageHandle {
    ImageHandle(raw: ImageManager.shared.texture(for: nsImage).map { self.images.add(.bitmap($0)) } ?? -1)
  }

  /// Draws a loaded image. With `tint`, a bitmap is a template (its alpha a mask in `tint`) and an
  /// SVG draws all of it in `tint`; without, each in its own colours (an SVG's `currentColor` is
  /// `.label`). `.help` labels it for automation.
  ///
  ///     let logo = ui.loadImage(named: "logo", bundle: .module)   // once
  ///     ui.image(logo, mode: .fit, .frame(width: 120))
  @inlinable
  public func image(_ handle: ImageHandle, mode: ImageMode = .natural, tint: float4? = nil, _ style: Style = .none) {
    self.appendImage(slot: handle.raw, tint: tint ?? .label, template: tint != nil, mode: mode, scale: nil, style)
  }

  /// Draws the image named `name`, loading it the first time: a dictionary lookup per frame. Keep a
  /// handle from `loadImage(named:bundle:)` where that matters.
  public func image(_ name: String, bundle: Bundle? = nil, mode: ImageMode = .natural, tint: float4? = nil, _ style: Style = .none) {
    let handle = self.loadImage(named: name, bundle: bundle)
    self.image(handle, mode: mode, tint: tint, style)
  }

  /// One of the design system's glyphs (`ThemeIcon`), in `color`: at its natural size, or scaled
  /// so its longer side is `size`. The retained `Image(icon:)`.
  ///
  ///     ui.icon(.chevronRight, size: 10, color: .secondaryLabel)
  public func icon(_ icon: ThemeIcon, size: Float? = nil, color: float4 = .label, _ style: Style = .none) {
    let slot = self.images.slot(for: icon)
    self.appendImage(slot: slot, tint: color, template: false, mode: .natural, scale: size, style)
  }

  @usableFromInline
  func appendImage(slot: Int32, tint: float4, template: Bool, mode: ImageMode, scale: Float?, _ style: Style) {
    var natural = slot >= 0 ? self.images.naturals[Int(slot)] : .zero
    if let scale, natural.x > 0, natural.y > 0 { natural *= scale / max(natural.x, natural.y) }
    var s = style
    switch mode {
    case .natural:
      if s.spec.x.mode == .fit { s.spec.x.mode = .fixed; s.spec.x.value = natural.x + s.spec.padding.y + s.spec.padding.w }
      if s.spec.y.mode == .fit { s.spec.y.mode = .fixed; s.spec.y.value = natural.y + s.spec.padding.x + s.spec.padding.z }
    case .stretch, .fill:
      s = Self.flexible(s)
    case .fit:
      if s.spec.x.mode == .fit, s.spec.x.max == .infinity { s.spec.x.mode = .grow }
    }
    let payload = self.nodes.images.append(ImagePayload(source: slot, tint: tint, template: template, mode: mode, natural: natural))
    var meta: Int32 = -1
    if !style.help.isEmpty {
      var m = NodeMeta(label: style.help, role: .image)
      m.tooltip = true
      meta = self.nodes.metas.append(m)
    }
    self.append(.image, s, payload: payload, meta: meta)
  }

  /// The rect an image is drawn in within its node's content rect (`origin`, `size`).
  @inline(__always)
  func imageRect(_ p: ImagePayload, origin: float2, size: float2) -> (origin: float2, size: float2) {
    let n = p.natural
    guard n.x > 0, n.y > 0, size.x > 0, size.y > 0, p.mode != .stretch else { return (origin, size) }
    let k = p.mode == .fill ? max(size.x / n.x, size.y / n.y) : min(size.x / n.x, size.y / n.y)
    let drawn = n * k
    return (origin + (size - drawn) * 0.5, drawn)
  }

  /// Draws image node `i` (its rect and clip in window-centred points).
  @inline(__always)
  func drawImage(_ i: Int, _ nodes: Nodes, _ graphics: Graphics2D, position: float2, size: float2, scale: Float, dim: Float) {
    let p = nodes.images[nodes.payload[i]]
    guard p.source >= 0 else { return }
    let s = nodes.spec[i]
    let contentOrigin = position + float2(s.padding.y, s.padding.x) * scale
    let contentSize = size - float2(s.padding.y + s.padding.w, s.padding.x + s.padding.z) * scale
    guard contentSize.x > 0, contentSize.y > 0 else { return }
    let (origin, drawn) = self.imageRect(p, origin: contentOrigin, size: contentSize)
    let clipMin = contentOrigin, clipMax = contentOrigin + contentSize
    switch self.images.entries[Int(p.source)] {
    case .bitmap(let texture):
      let visibleMin = simd_max(origin, clipMin)
      let visibleMax = simd_min(origin + drawn, clipMax)
      guard visibleMin.x < visibleMax.x, visibleMin.y < visibleMax.y else { return }
      var tint = p.tint
      tint.w = (p.template ? tint.w : 1) * dim
      graphics.draw(
        image: texture, at: visibleMin, size: visibleMax - visibleMin,
        uvMin: (visibleMin - origin) / drawn, uvMax: (visibleMax - origin) / drawn,
        tint: tint, template: p.template
      )
    case .svg(let icon):
      let foreground = p.tint, template = p.template
      graphics.draw(icon: icon, at: origin, size: drawn, clipMin: clipMin, clipMax: clipMax) { layer in
        var color = layer.resolvedColor(foreground: foreground, template: template)
        color.w *= dim
        return color
      }
    }
  }
}

// MARK: - Animated icons

/// An animated icon node's payload: its player's slot, colour and box.
@usableFromInline
struct GlyphPayload: BitwiseCopyable {
  @usableFromInline var slot: Int32
  @usableFromInline var color: float4
  @usableFromInline var tints: GlyphTintColumns
  @inlinable init(slot: Int32, color: float4, tints: GlyphTintColumns = GlyphTintColumns()) {
    self.slot = slot
    self.color = color
    self.tints = tints
  }
}

/// A `GlyphTints` as plain values, one colour per `GlyphTint` (NaN: not set), so a payload stays
/// a bit-copyable value in a column.
@usableFromInline
struct GlyphTintColumns: BitwiseCopyable {
  @usableFromInline var fill = float4(repeating: .nan)
  @usableFromInline var badge = float4(repeating: .nan)
  @usableFromInline var check = float4(repeating: .nan)
  @usableFromInline var swift = float4(repeating: .nan)
  @usableFromInline var fileType = float4(repeating: .nan)

  @inlinable init() {}

  init(_ tints: GlyphTints) {
    if let c = tints[.fill] { self.fill = c }
    if let c = tints[.badge] { self.badge = c }
    if let c = tints[.check] { self.check = c }
    if let c = tints[.swift] { self.swift = c }
    if let c = tints[.fileType] { self.fileType = c }
  }

  var tints: GlyphTints {
    var t = GlyphTints()
    if !self.fill.x.isNaN { t[.fill] = self.fill }
    if !self.badge.x.isNaN { t[.badge] = self.badge }
    if !self.check.x.isNaN { t[.check] = self.check }
    if !self.swift.x.isNaN { t[.swift] = self.swift }
    if !self.fileType.x.isNaN { t[.fileType] = self.fileType }
    return t
  }
}

/// What plays an `animatedIcon` from its host, as the retained `AnimatedIcon.Trigger`.
public enum AnimatedIconTrigger: UInt8, Sendable, BitwiseCopyable {
  /// The host's hover and press (the default).
  case hover
  /// The same, and a click on the host flips `active` and plays it, the state kept by the
  /// icon's id; `active` is only its starting state, as the retained `AnimatedIcon(trigger: .click)`.
  case click
}

extension ImmediateContext {
  /// One of the design system's animated glyphs, played as the retained `AnimatedIcon` plays it:
  /// its host (the innermost button, row or other control it is recorded in) plays a one-shot as
  /// the pointer enters and squashes it while pressed; `active` holds an end state (nil: none);
  /// `loop` repeats a motion; `mount` plays an entrance when it first appears; `speed` scales how
  /// fast it plays (0.5 is half speed); `tints` colours the parts the page may colour (a split's
  /// fill, the bell's badge, the checkmark…). At its natural box, or scaled so the longer side is
  /// `size`. Frames are asked for only while it moves. `trigger: .click` makes a click on the host
  /// flip `active` (held by the icon's id, so the page keeps no state) and play; an icon with it
  /// reports `active` as its automation value (1 or 0), labelled by its `.help` ("Animated icon"
  /// without one).
  ///
  ///     ui.animatedIcon(.chevronRight, active: isOpen, size: 10, color: .secondaryLabel)
  ///     ui.button("Like") { … ui.animatedIcon(.heart, trigger: .click) … }
  public func animatedIcon(
    _ glyph: AnimatedGlyph, active: Bool? = nil, loop: Bool = false, mount: Bool = false, speed: Float = 1,
    tints: GlyphTints = GlyphTints(), size: Float? = nil, color: float4 = .label, trigger: AnimatedIconTrigger = .hover,
    _ style: Style = .none
  ) {
    let playerTrigger: AnimatedGlyphTrigger = trigger == .click ? .click : .hover
    // Its id: the glyph under the innermost container that has one (the control it sits in).
    // Two of one glyph in one control share a player; wrap one in `ui.id` to part them.
    var host: UInt64 = 0
    var a = self.stack.count - 1
    while a > 0, host == 0 { host = self.nodes.id[self.stack[a]]; a -= 1 }
    let id = self.id(UInt64(truncatingIfNeeded: glyph.hashValue) ^ IDHash.mix(host, IDHash.p1))
    let isNew = self.glyphSlots.existing(id) < 0
    let slot = Int(self.glyphSlots.slot(for: id, frame: self.frame))
    if slot >= self.glyphPlayers.count {
      self.glyphPlayers.append(AnimatedGlyphPlayer(glyph, trigger: playerTrigger, active: active, loop: loop, speed: speed, playsMount: mount, now: self.time))
      if mount { _ = self.glyphPlayers[slot].playEntrance(now: self.time) }
    } else if isNew || self.glyphPlayers[slot].glyph != glyph {
      self.glyphPlayers[slot].release()
      self.glyphPlayers[slot] = AnimatedGlyphPlayer(glyph, trigger: playerTrigger, active: active, loop: loop, speed: speed, playsMount: mount, now: self.time)
      if mount { _ = self.glyphPlayers[slot].playEntrance(now: self.time) }
    }
    // The host: the innermost open container that takes pointer input.
    var hovered = false, pressed = false
    var k = self.stack.count - 1
    while k > 0 {
      let node = self.stack[k]
      if self.nodes.interact[node] >= 0 {
        let hostID = self.nodes.id[node]
        hovered = self.hoverID == hostID
        pressed = self.activeID == hostID && (self.input.leftMousePressed || self.input.leftMouseDown)
        break
      }
      k -= 1
    }
    if self.glyphPlayers[slot].speed != speed { self.glyphPlayers[slot].setSpeed(speed) }
    if self.glyphPlayers[slot].trigger != playerTrigger { self.glyphPlayers[slot].trigger = playerTrigger }
    _ = self.glyphPlayers[slot].setHost(hovered: hovered, pressed: pressed, now: self.time)
    // A click icon keeps its own state: `active` only started it (the player was made with it).
    if trigger == .hover { _ = self.glyphPlayers[slot].setActive(active, now: self.time) }
    _ = self.glyphPlayers[slot].setLoop(loop, now: self.time)
    _ = self.glyphPlayers[slot].advance(to: self.time)
    if self.glyphPlayers[slot].isMoving, !loop { self.wantsFrame = true }
    if let wake = self.glyphPlayers[slot].armWake() { self.wake(at: wake) }

    let box = self.glyphPlayers[slot].naturalBox
    let extent = size.map { box * ($0 / max(box.x, box.y)) } ?? box
    var s = style
    if s.spec.x.mode == .fit { s.spec.x.mode = .fixed; s.spec.x.value = extent.x + s.spec.padding.y + s.spec.padding.w }
    if s.spec.y.mode == .fit { s.spec.y.mode = .fixed; s.spec.y.value = extent.y + s.spec.padding.x + s.spec.padding.z }
    let payload = self.nodes.glyphs.append(GlyphPayload(slot: Int32(slot), color: color, tints: GlyphTintColumns(tints)))
    var meta: Int32 = -1
    if !style.help.isEmpty || trigger == .click {
      var m = NodeMeta(label: style.help.isEmpty ? "Animated icon" : style.help, role: .image)
      m.tooltip = !style.help.isEmpty
      if trigger == .click { m.value = (self.glyphPlayers[slot].active ?? false) ? 1 : 0 }
      meta = self.nodes.metas.append(m)
    }
    self.append(.icon, s, payload: payload, meta: meta)
  }

  /// Draws animated icon node `i`: its player poses its parts for now and issues them.
  @inline(__always)
  func drawGlyph(_ i: Int, _ nodes: Nodes, _ graphics: Graphics2D, position: float2, size: float2, scale: Float, dim: Float) {
    let p = nodes.glyphs[nodes.payload[i]]
    let slot = Int(p.slot)
    guard slot >= 0, slot < self.glyphPlayers.count else { return }
    let s = nodes.spec[i]
    let origin = position + float2(s.padding.y, s.padding.x) * scale
    let extent = size - float2(s.padding.y + s.padding.w, s.padding.x + s.padding.z) * scale
    guard extent.x > 0, extent.y > 0 else { return }
    self.glyphPlayers[slot].draw(in: graphics, topLeft: origin, extent: extent, color: p.color, tints: p.tints.tints, opacity: dim)
  }
}
