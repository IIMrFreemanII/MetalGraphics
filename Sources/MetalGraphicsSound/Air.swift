/// What all sounds here share: how often they are sampled, and the air they go through, at 15 °C.
public enum Air {
  /// Samples a second of the machine's own time.
  public static let rate = 48_000.0
  /// m/s and kg/m³.
  public static let speed = 340.3, density = 1.225
  /// Pa: what a level of 0 dB means.
  public static let quiet = 2e-5
}
