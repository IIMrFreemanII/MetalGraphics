import CoreGraphics
import MetalGraphicsCore
import simd

/// A native view shown by `ui.nativeView`: its index in the context's table, made once per host.
public struct NativeViewHandle: Hashable, Sendable, BitwiseCopyable {
  @usableFromInline let raw: Int32
  @inlinable init(raw: Int32) { self.raw = raw }
}

extension ImmediateContext {
  /// The handle `host` is shown by, registered the first time. The context keeps every host it
  /// was given for its life: keep one host per view, not one per frame.
  public func nativeViewHandle(_ host: NativeViewHost) -> NativeViewHandle {
    let key = ObjectIdentifier(host)
    if let raw = self.nativeHostIndex[key] { return NativeViewHandle(raw: raw) }
    let raw = Int32(self.nativeHosts.count)
    self.nativeHosts.append(host)
    self.nativeHostIndex[key] = raw
    return NativeViewHandle(raw: raw)
  }

  /// An AppKit view here (`NativeViewHost`): the retained `NativeView`. It takes the host's
  /// `idealSize` unless the style sizes it, is cut to the clip around it, and is hidden on a frame
  /// that does not draw it. In a scroll view (a `chatTranscript`) an `.automatic` host lets the
  /// wheel past it to the UI. `sizesToContent` takes its height from the host's `contentSize`
  /// (read as the frame is recorded: ask for a frame when the content reports a new size). A
  /// dictionary lookup per frame; `nativeView(_:NativeViewHandle)` skips it.
  ///
  ///     ui.nativeView(docs, .height(320))
  public func nativeView(_ host: NativeViewHost, _ style: Style = .none, sizesToContent: Bool = false) {
    self.nativeView(self.nativeViewHandle(host), style, sizesToContent: sizesToContent)
  }

  public func nativeView(_ handle: NativeViewHandle, _ style: Style = .none, sizesToContent: Bool = false) {
    let host = self.nativeHosts[Int(handle.raw)]
    var s = style
    if sizesToContent {
      if s.spec.x.mode == .fit { s.spec.x.mode = .grow; s.spec.x.max = .infinity }
      s.spec.y.mode = .fixed
      s.spec.y.value = Float(host.contentSize?.height ?? host.idealSize.height) + s.spec.padding.x + s.spec.padding.z
    }
    if s.spec.x.mode == .fit {
      s.spec.x.mode = .fixed
      s.spec.x.value = Float(host.idealSize.width) + s.spec.padding.y + s.spec.padding.w
    }
    if s.spec.y.mode == .fit {
      s.spec.y.mode = .fixed
      s.spec.y.value = Float(host.idealSize.height) + s.spec.padding.x + s.spec.padding.z
    }
    var meta: Int32 = -1
    if !style.help.isEmpty {
      meta = self.nodes.metas.append(NodeMeta(label: style.help, role: .nativeView))
    } else if let label = host.label {
      meta = self.nodes.metas.append(NodeMeta(label: ImText(label), role: .nativeView))
    }
    // In a scroll view: an `.automatic` host lets the wheel past it.
    var inScroll = false
    for level in 0..<self.stack.count where self.nodes.kind[self.stack.base[level]] == .scroll {
      inScroll = true
      break
    }
    // The flag rides in the payload's top bit: every node flag is taken.
    self.append(.native, s, payload: handle.raw | (inScroll ? Self.nativePassesScroll : 0), meta: meta)
  }

  /// Draws the content background where the view goes (seen until it arrives) and places the
  /// view there, cut to the clip it is drawn under.
  func drawNativeView(_ i: Int, _ nodes: Nodes, _ graphics: Graphics2D, position: float2, size: float2, dim: Float) {
    guard size.x > 0, size.y > 0 else { return }
    var color = float4.contentBackground
    color.w *= dim
    graphics.draw(square: Square(position: position + size * 0.5, size: size, color: color))
    let topLeft = position + graphics.size * 0.5
    let frame = CGRect(x: CGFloat(topLeft.x), y: CGFloat(topLeft.y), width: CGFloat(size.x), height: CGFloat(size.y))
    var visible = CGRect(x: 0, y: 0, width: CGFloat(graphics.size.x), height: CGFloat(graphics.size.y))
    if let clip = graphics.currentClipBounds {
      visible = visible.intersection(CGRect(
        x: CGFloat(clip.x), y: CGFloat(clip.y), width: CGFloat(clip.z - clip.x), height: CGFloat(clip.w - clip.y)))
    }
    let shown = frame.intersection(visible)
    guard !shown.isNull, shown.width > 0, shown.height > 0 else { return }
    let payload = nodes.payload[i]
    let host = self.nativeHosts[Int(payload & ~Self.nativePassesScroll)]
    graphics.nativeViews.place(host, NativeViewPlacement(
      frame: frame, clip: shown, opacity: dim,
      passesScroll: host.scrolling.passesScroll(inScrollingRows: payload & Self.nativePassesScroll != 0)))
  }

  /// A native node's payload bit: it sits in a scroll view.
  static var nativePassesScroll: Int32 { 1 << 30 }

  /// The host index of a native node's payload.
  func nativeHostIndex(_ payload: Int32) -> Int {
    Int(payload & ~Self.nativePassesScroll)
  }
}
