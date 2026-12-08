public typealias float3 = SIMD3<Float>

// MARK: - float3

public extension float3 {
  static package let up: float3 = .init(0, 1, 0)
  static package let down: float3 = .init(0, -1, 0)
  static package let forward: float3 = .init(0, 0, 1)
  static package let back: float3 = .init(0, 0, -1)
  static package let left: float3 = .init(-1, 0, 0)
  static package let right: float3 = .init(1, 0, 0)

  package var xy: float2 {
    get {
      float2(x, y)
    }
    set(new) {
      x = new.x
      y = new.y
    }
  }

  package var width: Float {
    x
  }

  package var height: Float {
    y
  }

  package var depth: Float {
    z
  }
}
