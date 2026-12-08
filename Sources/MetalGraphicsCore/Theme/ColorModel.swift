import simd

/// Hue, saturation and brightness, each 0...1, of an RGB colour: what a colour picker's sliders
/// edit. Kept apart from the colour itself so a grey keeps its hue while the saturation passes
/// through zero. Shared by the retained `ColorPickerPanel` and the immediate `colorPickerPanel`.
public struct HSBColor: Equatable, Sendable {
  public var hue: Float
  public var saturation: Float
  public var brightness: Float

  @inlinable
  public init(hue: Float, saturation: Float, brightness: Float) {
    self.hue = hue
    self.saturation = saturation
    self.brightness = brightness
  }

  /// The hue, saturation and brightness of `rgb` (its alpha is not part of them).
  public init(rgb color: float4) {
    let (r, g, b) = (color.x, color.y, color.z)
    let high = max(r, g, b)
    let low = min(r, g, b)
    let delta = high - low
    var hue: Float = 0
    if delta > 0 {
      if high == r {
        hue = (g - b) / delta
      } else if high == g {
        hue = 2 + (b - r) / delta
      } else {
        hue = 4 + (r - g) / delta
      }
      hue /= 6
      if hue < 0 { hue += 1 }
    }
    self.init(hue: hue, saturation: high > 0 ? delta / high : 0, brightness: high)
  }

  /// The RGB colour with this hue, saturation and brightness, and `alpha`.
  public func rgb(alpha: Float) -> float4 {
    let (h, s, v) = (self.hue, self.saturation, self.brightness)
    let sector = (h - floor(h)) * 6
    let f = sector - floor(sector)
    let p = v * (1 - s)
    let q = v * (1 - s * f)
    let t = v * (1 - s * (1 - f))
    let rgb: float3
    switch Int(sector) % 6 {
    case 0: rgb = float3(v, t, p)
    case 1: rgb = float3(q, v, p)
    case 2: rgb = float3(p, v, t)
    case 3: rgb = float3(p, q, v)
    case 4: rgb = float3(t, p, v)
    default: rgb = float3(v, p, q)
    }
    return float4(rgb, alpha)
  }
}

/// The colours a picker offers beside its sliders.
public enum ColorSwatches {
  /// 12 hues in three shades, and a row of greys.
  public static let standard: [[float4]] = {
    let shades: [(s: Float, b: Float)] = [(0.35, 1), (0.8, 0.95), (0.9, 0.6)]
    var rows = shades.map { shade in
      (0 ..< 12).map { HSBColor(hue: Float($0) / 12, saturation: shade.s, brightness: shade.b).rgb(alpha: 1) }
    }
    rows.append((0 ..< 12).map { let v = 1 - Float($0) / 11; return float4(v, v, v, 1) })  // design: the picker's greys
    return rows
  }()
}
