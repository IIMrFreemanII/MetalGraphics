import Foundation

/// What an `AirVolume` holds, as plain numbers, for a renderer that cannot read its textures. Those of each grid lie x by x, then y by y, without gaps; `AirVolume` says what they are.
public struct AirNumbers: Sendable {
  public struct Grid: Sendable {
    public var size: SIMD3<Int>, bytes: Data

    public init(size: SIMD3<Int>, bytes: Data) { (self.size, self.bytes) = (size, bytes) }
  }
  /// One half float for each cell of a brick. There are no more bricks in a row, rows in a layer and layers than it takes for those in use.
  public var bricks: Grid
  /// Two whole numbers of 16 bits and two half floats for each place: the first for smoke, the second for flames, which is 0 where there are none.
  public var pages, most: Grid
  /// Four half floats each.
  public var fire, lightness: Grid?
  /// A whole number of 16 bits.
  public var heads: Grid?
  public var embers, skins: Data?

  public init(bricks: Grid, pages: Grid, most: Grid, fire: Grid? = nil, lightness: Grid? = nil, heads: Grid? = nil, embers: Data? = nil, skins: Data? = nil) {
    (self.bricks, self.pages, self.most, self.fire, self.lightness, self.heads, self.embers, self.skins) = (bricks, pages, most, fire, lightness, heads, embers, skins)
  }
}
