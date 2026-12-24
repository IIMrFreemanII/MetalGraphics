import simd

/// How a machine sounds, as far as its simulation does not know that: how its pipes go on, and where its parts are. Lengths in metres, places
/// with everything at rest, in the space of its chassis or, without one, in that of the whole machine. What makes the sound of it is
/// `MetalGraphicsSound`; nothing that the machine does depends on it.
public struct MachineVoice: Equatable, Sendable {
  /// A piece of pipe. With wool around it, `can` is the bore of the can that holds that.
  public struct Tube: Equatable, Sendable {
    public var length, bore: Double
    public var can: Double?
    public init(length: Double, bore: Double, can: Double? = nil) {
      self.length = length
      self.bore = bore
      self.can = can
    }
  }
  /// What all cylinders blow through and breathe in through.
  public struct Engine: Equatable, Sendable {
    /// The pipe of each cylinder, what follows where they meet, and where that ends.
    public var header: Tube, pipes: [Tube], mouth: SIMD3<Double>
    /// The control that takes the silencer off below a half. Then all ends before the first can, at `end`.
    public var silencer: Int?, end: SIMD3<Double>
    /// The way the gas flies there, of length 1.
    public var way: SIMD3<Double>
    /// The pipe to each cylinder, the chamber before them in m³, and the throat in front of it that ends in the open.
    public var runner: Tube, volume: Double, throat: Tube, inlet: SIMD3<Double>
    /// The middle of its cylinders.
    public var block: SIMD3<Double>
    public init(
      header: Tube, pipes: [Tube], mouth: SIMD3<Double>, silencer: Int? = nil, end: SIMD3<Double>? = nil, way: SIMD3<Double>? = nil, runner: Tube, volume: Double, throat: Tube,
      inlet: SIMD3<Double>, block: SIMD3<Double> = .zero
    ) {
      self.header = header
      self.pipes = pipes
      self.mouth = mouth
      self.silencer = silencer
      self.end = end ?? mouth
      self.way = way ?? (simd_distance(self.end, mouth) > 1e-6 ? simd_normalize(mouth - self.end) : [0, 0, -1])
      self.runner = runner
      self.volume = volume
      self.throat = throat
      self.inlet = inlet
      self.block = block
    }
  }
  public var engine: Engine?
  public init(engine: Engine? = nil) { self.engine = engine }
}
