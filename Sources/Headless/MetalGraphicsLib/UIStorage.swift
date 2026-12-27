import Synchronization

/// Values that outlive what shows them, for as long as the program runs; `state.save` keeps `values` for the next one. An app with windows has them in its
/// preferences (`Sources/MetalGraphicsCore/Storage/UIStorage.swift`).
public enum UIStorage {
  private static let kept = Mutex([String: String]())
  public static var values: [String: String] {
    get { kept.withLock { $0 } }
    set { kept.withLock { $0 = newValue } }
  }
  public static func value<T: RawRepresentable>(_ key: String, default value: T) -> T where T.RawValue == String {
    kept.withLock { $0[key] }.flatMap(T.init(rawValue:)) ?? value
  }
  public static func set<T: RawRepresentable>(_ value: T, for key: String) where T.RawValue == String {
    kept.withLock { $0[key] = value.rawValue }
  }
}
