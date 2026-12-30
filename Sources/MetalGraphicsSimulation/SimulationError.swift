import Foundation

/// What keeps a simulation from going on, in words for whoever asked for it.
public struct SimulationError: LocalizedError, Equatable, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}
