import Foundation
import Metal
import os

public struct SceneShaderError: LocalizedError, Sendable {
  public let message: String
  public init(message: String) { self.message = message }
  public var errorDescription: String? { message }
}

/// Process-wide override of the scene shader library. `load` replaces the bundled
/// `Scene.metal` with source text; every `SceneGPU` rebuilds its pipeline from it before
/// its next frame. A failed load changes nothing.
public final class SceneShaderLibrary: @unchecked Sendable {
  public static let shared = SceneShaderLibrary()

  private struct State {
    var source: String?
    var generation: UInt64 = 0
    /// Libraries compiled from `source`, one per device (keyed by registry ID).
    var libraries: [UInt64: any MTLLibrary] = [:]
    var observers: [UUID: @Sendable () -> Void] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// Increments on every successful load or reset.
  public var generation: UInt64 { state.withLock { $0.generation } }

  /// Compiles `source` (the complete text of Scene.metal), checks it contains `sceneVertex` and
  /// `sceneFragment` and that a render pipeline can be built from it, then makes it current.
  /// On failure throws `SceneShaderError` with the compiler's message and changes nothing.
  public func load(source: String, device: any MTLDevice) throws {
    let library = try Self.compile(source, device: device)
    for name in ["sceneVertex", "sceneFragment"] where !library.functionNames.contains(name) {
      throw SceneShaderError(message: "The shader source does not define \(name).")
    }
    do {
      _ = try Self.makePipeline(library: library, device: device)
    } catch {
      throw SceneShaderError(message: "A render pipeline could not be built: \(error.localizedDescription)")
    }
    let callbacks = state.withLock { state -> [@Sendable () -> Void] in
      state.source = source
      state.libraries = [device.registryID: library]
      state.generation += 1
      return Array(state.observers.values)
    }
    callbacks.forEach { $0() }
  }

  /// Back to the library bundled with the package.
  public func reset() {
    let callbacks = state.withLock { state -> [@Sendable () -> Void] in
      state.source = nil
      state.libraries = [:]
      state.generation += 1
      return Array(state.observers.values)
    }
    callbacks.forEach { $0() }
  }

  /// Called (on any thread) after a successful load or reset, e.g. to request redraws.
  @discardableResult
  public func addObserver(_ callback: @escaping @Sendable () -> Void) -> UUID {
    let id = UUID()
    state.withLock { $0.observers[id] = callback }
    return id
  }

  public func removeObserver(_ id: UUID) {
    state.withLock { _ = $0.observers.removeValue(forKey: id) }
  }

  /// The current generation and, when an override is active, its library for `device`
  /// (compiled lazily for devices other than the one that loaded it). Nil library: use the bundled one.
  func current(for device: any MTLDevice) throws -> (generation: UInt64, library: (any MTLLibrary)?) {
    let snapshot = state.withLock { ($0.generation, $0.source, $0.libraries[device.registryID]) }
    guard let source = snapshot.1 else { return (snapshot.0, nil) }
    if let library = snapshot.2 { return (snapshot.0, library) }
    let library = try Self.compile(source, device: device)
    state.withLock { state in
      // Cache only if no load or reset happened while compiling.
      if state.generation == snapshot.0 { state.libraries[device.registryID] = library }
    }
    return (snapshot.0, library)
  }

  private static func compile(_ source: String, device: any MTLDevice) throws -> any MTLLibrary {
    let options = MTLCompileOptions()
    options.languageVersion = .version4_0
    do {
      return try device.makeLibrary(source: source, options: options)
    } catch {
      throw SceneShaderError(message: error.localizedDescription)
    }
  }

  static func makePipeline(library: any MTLLibrary, device: any MTLDevice) throws -> any MTLRenderPipelineState {
    let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
      let function = MTL4LibraryFunctionDescriptor()
      function.library = library
      function.name = name
      return function
    }
    let descriptor = MTL4RenderPipelineDescriptor()
    descriptor.vertexFunctionDescriptor = function("sceneVertex")
    descriptor.fragmentFunctionDescriptor = function("sceneFragment")
    descriptor.colorAttachments[0].pixelFormat = .rgba8Unorm
    return try compiler.makeRenderPipelineState(descriptor: descriptor)
  }
}
