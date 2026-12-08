public struct Rect: Sendable {
  package var position: float2
  package var size: float2

  package init(position: float2 = float2(), size: float2 = float2()) {
    self.position = position
    self.size = size
  }

  package init(x: Float = 0, y: Float = 0, width: Float = 0, height: Float = 0) {
    self.position = float2(x, y)
    self.size = float2(width, height)
  }

  package var center: float2 {
    self.position + self.size * 0.5
  }

  package var width: Float {
    self.size.x
  }

  package var height: Float {
    self.size.y
  }

  package var minX: Float {
    self.position.x
  }

  package var minY: Float {
    self.position.y
  }

  package var maxX: Float {
    self.position.x + self.size.x
  }

  package var maxY: Float {
    self.position.y + self.size.y
  }

  /// Returns a new rect that is smaller than the given rect by the amount of inset in the horizontal and vertical directions.
  package func deflate(by inset: Inset) -> Rect {
    Rect(
      position: self.position + inset.topLeft,
      size: inset.deflate(size: self.size)
    )
  }

  /// Returns a new rect that is bigger than the given rect by the amount of inset in the horizontal and vertical directions.
  package func inflate(by inset: Inset) -> Rect {
    Rect(
      position: self.position,
      size: inset.inflate(size: self.size)
    )
  }
}
