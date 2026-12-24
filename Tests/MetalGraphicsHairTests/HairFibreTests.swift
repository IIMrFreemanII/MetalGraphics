import Foundation
import Metal
import XCTest
import simd

/// The hair scattering formulas of `Shaders/HairFibre.h`, checked against `PbrtHair`, a double-precision
/// port of pbrt-v4's `HairBxDF` (Chiang et al. 2016) written from the published code, not from the shader.
/// The header is compiled at run time with test kernels after it, as the app compiles it (fast math).
final class HairFibreTests: XCTestCase {
  /// The shader's value and pdf agree with the double port over random fibres and directions, some of them
  /// straight along the hair.
  func testMatchesPbrt() throws {
    let gpu = try Self.gpu()
    var random = Random(seed: 0x4861_6972)
    let count = 50_000
    var cases: [Case] = []
    cases.reserveCapacity(count)
    for _ in 0..<count {
      let absorb = SIMD3<Float>(random.float(0, 4), random.float(0, 4), random.float(0, 4))
      let fibre = Fibre(
        absorb: absorb, across: random.float(-0.98, 0.98),
        roughness: random.float(0.1, 1), around: random.float(0.1, 1),
        tilt: random.float(0, 5) * .pi / 180)
      cases.append(Case(fibre: fibre, wo: random.direction(), wi: random.direction()))
      // Straight along the hair, where a direction points nowhere around it.
      if cases.count % 100 == 0 {
        let along = SIMD3<Float>(cases.count % 200 == 0 ? 1 : -1, 0, 0)
        if cases.count % 400 < 200 { cases[cases.count - 1].wi = along } else { cases[cases.count - 1].wo = along }
      }
    }

    let input = try gpu.buffer(cases.flatMap(\.packed))
    let output = try gpu.buffer(count: count, of: SIMD4<Float>.self)
    try gpu.run("evaluateCases", buffers: [input, output], threads: count)
    let results = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)

    var worstRelative = 0.0
    var worstAbsolute = 0.0
    var worstCase = ""
    var failures = 0
    for (index, one) in cases.enumerated() {
      let reference = one.fibre.pbrt.evaluate(wo: SIMD3<Double>(one.wo), wi: SIMD3<Double>(one.wi))
      let expected = SIMD4<Double>(reference.value, reference.pdf)
      let got = SIMD4<Double>(results[index])
      var failed = false
      for channel in 0..<4 {
        let difference = abs(got[channel] - expected[channel])
        if expected[channel] > 1e-4 {
          let relative = difference / expected[channel]
          if relative > worstRelative || relative.isNaN {
            worstRelative = relative
            worstCase = "channel \(channel): shader \(got[channel]), pbrt \(expected[channel]), \(one)"
          }
          failed = failed || !(relative < 1e-3)
        } else {
          worstAbsolute = max(worstAbsolute, difference)
          failed = failed || !(difference < 1e-6)
        }
      }
      if failed { failures += 1 }
    }
    print("testMatchesPbrt: \(count) cases, largest relative difference \(worstRelative), "
      + "largest absolute difference below 1e-4 \(worstAbsolute), \(failures) cases outside the bounds")
    print("testMatchesPbrt: worst \(worstCase)")
    XCTAssertEqual(failures, 0, "worst relative \(worstRelative): \(worstCase)")
  }

  /// A fibre that absorbs nothing sends back all the light that reaches it.
  func testWhiteFibreReturnsAllLight() throws {
    let gpu = try Self.gpu()
    let betas: [Float] = [0.1, 0.3, 0.6, 1]
    let directions = [SIMD3<Float>(0.1, 0.9, 0.4), SIMD3<Float>(-0.6, -0.5, 0.6), SIMD3<Float>(0.9, 0.1, -0.4)]
      .map { simd_normalize($0) }
    var worstSampled = 0.0
    var worstUniform = 0.0
    var samples = 0
    for roughness in betas {
      for around in betas {
        for (index, wo) in directions.enumerated() {
          let fibre = Fibre(absorb: .zero, across: 0, roughness: roughness, around: around, tilt: 2 * .pi / 180)
          let name = "beta_m \(roughness), beta_n \(around), wo \(wo)"
          let seed = UInt32(index) &+ UInt32(roughness * 1000) &* 4099 &+ UInt32(around * 1000) &* 65537

          let sampled = try gpu.integrate(.scattered, fibre: fibre, wo: wo, width: 64, height: 1024, seed: seed)
          samples += 64 * 1024
          for channel in 0..<3 {
            let energy = sampled[channel]
            worstSampled = max(worstSampled, abs(energy - 1))
            XCTAssertEqual(energy, 1, accuracy: 0.01, "sampled, \(name)")
          }

          guard roughness >= 0.3, around >= 0.3 else { continue }
          let uniform = try gpu.integrate(.uniform, fibre: fibre, wo: wo, width: 512, height: 512, seed: seed)
          samples += 512 * 512
          for channel in 0..<3 {
            let energy = uniform[channel]
            worstUniform = max(worstUniform, abs(energy - 1))
            XCTAssertEqual(energy, 1, accuracy: 0.01, "uniform, \(name)")
          }
        }
      }
    }
    print("testWhiteFibreReturnsAllLight: \(samples) samples, largest |energy - 1|: "
      + "sampled with scatter \(worstSampled), uniform on the sphere \(worstUniform)")
    XCTAssertGreaterThan(samples, 1_000_000)
  }

  /// The pdf integrates to one over the sphere.
  func testChancesSumToOne() throws {
    let gpu = try Self.gpu()
    for (index, one) in Self.fibres.enumerated() {
      let total = try gpu.integrate(.grid, fibre: one.fibre, wo: one.wo, width: 1024, height: 1024, seed: 0)[3]
      print("testChancesSumToOne: fibre \(index) integral \(total)")
      XCTAssertEqual(total, 1, accuracy: 0.01, "fibre \(index): \(one.fibre)")
    }
  }

  /// The directions `scatter` draws are spread as the pdf says.
  func testSampledDirectionsFollowTheFormula() throws {
    let gpu = try Self.gpu()
    let bins = 16 * 32
    let draws = 4_000_000
    for (index, one) in Self.fibres.prefix(4).enumerated() {
      var setup = one.fibre.setup(wo: one.wo, a: 1000, b: UInt32(index) + 1)
      let histogram = try gpu.buffer(count: bins, of: UInt32.self)
      try gpu.run("histogram", setup: &setup, buffers: [histogram], threads: draws / 1000)
      let integrals = try gpu.buffer(count: bins, of: Float.self)
      try gpu.run("binChances", setup: &setup, buffers: [integrals], threads: bins)

      let counts = histogram.contents().bindMemory(to: UInt32.self, capacity: bins)
      let chances = integrals.contents().bindMemory(to: Float.self, capacity: bins)
      var distance = 0.0
      var worstSigma = 0.0
      var total = 0
      for bin in 0..<bins {
        let observed = Double(counts[bin])
        let expected = Double(chances[bin]) * Double(draws)
        total += Int(counts[bin])
        distance += 0.5 * abs(observed - expected) / Double(draws)
        guard expected > 2000 else { continue }
        let allowed = 5 * expected.squareRoot() + 0.01 * expected
        worstSigma = max(worstSigma, abs(observed - expected) / allowed)
        XCTAssertLessThanOrEqual(
          abs(observed - expected), allowed, "fibre \(index), bin \(bin): \(observed) drawn, \(expected) expected")
      }
      print("testSampledDirectionsFollowTheFormula: fibre \(index) total variation \(distance), "
        + "worst bin at \(worstSigma) of its allowance, \(total) directions binned")
      XCTAssertEqual(total, draws, "fibre \(index): a direction was not a number")
      XCTAssertLessThan(distance, 0.01, "fibre \(index)")
    }
  }

  /// The double port alone: a white fibre returns all light and its pdf integrates to one, both over a
  /// uniform grid in the sine of theta and phi (equal areas of the sphere).
  func testReferenceIsSound() {
    let wide = 96
    let tall = 64
    let area = 4 * Double.pi / Double(wide * tall)
    for beta in [0.3, 0.6, 1.0] {
      for wo in [SIMD3<Double>(0.1, 0.9, 0.4), SIMD3<Double>(-0.7, -0.5, 0.5)].map({ simd_normalize($0) }) {
        var energy = 0.0
        var chance = 0.0
        let offsets = 10
        for offset in 0..<offsets {
          let across = -1 + (Double(offset) + 0.5) * 2 / Double(offsets)
          let fibre = PbrtHair(
            h: across, eta: 1.55, absorb: .zero, betaM: beta, betaN: beta, alpha: 2 * .pi / 180)
          for row in 0..<tall {
            let x = -1 + (Double(row) + 0.5) * 2 / Double(tall)
            let around = (1 - x * x).squareRoot()
            for column in 0..<wide {
              let phi = -Double.pi + (Double(column) + 0.5) * 2 * .pi / Double(wide)
              let wi = SIMD3<Double>(x, around * cos(phi), around * sin(phi))
              let result = fibre.evaluate(wo: wo, wi: wi)
              energy += result.value.x * area / Double(offsets)
              chance += result.pdf * area / Double(offsets)
            }
          }
        }
        print("testReferenceIsSound: beta \(beta), wo.x \(wo.x): energy \(energy), pdf integral \(chance)")
        XCTAssertEqual(energy, 1, accuracy: 0.01, "beta \(beta)")
        XCTAssertEqual(chance, 1, accuracy: 0.01, "beta \(beta)")
      }
    }
  }

  // MARK: - Fibres

  /// Fibres for the integrals; the first four are also histogrammed.
  private static let fibres: [(fibre: Fibre, wo: SIMD3<Float>)] = [
    (Fibre(absorb: .zero, across: 0.3, roughness: 0.3, around: 0.3, tilt: 2 * .pi / 180),
     simd_normalize(SIMD3(0.2, 0.9, 0.3))),
    (Fibre(absorb: SIMD3(0.2, 0.6, 1.8), across: -0.7, roughness: 0.15, around: 0.2, tilt: 3 * .pi / 180),
     simd_normalize(SIMD3(-0.5, 0.4, 0.75))),
    (Fibre(absorb: SIMD3(3.5, 2.0, 0.1), across: 0.9, roughness: 0.6, around: 0.5, tilt: 5 * .pi / 180),
     simd_normalize(SIMD3(0.7, -0.6, 0.3))),
    (Fibre(absorb: SIMD3(0.05, 0.1, 0.2), across: -0.1, roughness: 1, around: 0.9, tilt: 0),
     simd_normalize(SIMD3(-0.85, -0.2, -0.5))),
    (Fibre(absorb: SIMD3(1, 1.5, 2), across: 0.55, roughness: 0.1, around: 0.1, tilt: 2 * .pi / 180),
     simd_normalize(SIMD3(0.4, 0.1, 0.9))),
    (Fibre(absorb: SIMD3(4, 0, 4), across: 0.97, roughness: 0.35, around: 0.8, tilt: 4 * .pi / 180),
     simd_normalize(SIMD3(0.96, 0.2, -0.2))),
  ]

  /// The arguments of `fibre::make`, with the index of refraction of hair.
  private struct Fibre {
    var absorb: SIMD3<Float>
    var across: Float
    var roughness: Float
    var around: Float
    var tilt: Float
    var bend: Float = 1.55

    var pbrt: PbrtHair {
      PbrtHair(
        h: Double(across), eta: Double(bend), absorb: SIMD3<Double>(absorb),
        betaM: Double(roughness), betaN: Double(around), alpha: Double(tilt))
    }

    var packed: [SIMD4<Float>] { [SIMD4(absorb, across), SIMD4(roughness, around, tilt, bend)] }

    func setup(wo: SIMD3<Float>, a: UInt32, b: UInt32) -> Setup {
      Setup(
        absorbAcross: packed[0], shape: packed[1], wo: SIMD4(wo, 0), numbers: SIMD4(a, b, 0, 0))
    }
  }

  private struct Case {
    var fibre: Fibre
    var wo: SIMD3<Float>
    var wi: SIMD3<Float>
    var packed: [SIMD4<Float>] { fibre.packed + [SIMD4(wo, 0), SIMD4(wi, 0)] }
  }

  /// The constants of the integrating kernels; the same layout as `Setup` in the kernels.
  private struct Setup {
    var absorbAcross: SIMD4<Float>
    var shape: SIMD4<Float>
    var wo: SIMD4<Float>
    var numbers: SIMD4<UInt32>
  }

  /// SplitMix64, so every run checks the same configurations.
  private struct Random {
    var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }

    mutating func float(_ low: Float, _ high: Float) -> Float {
      low + (high - low) * Float(next() >> 40) * 0x1p-24
    }

    mutating func direction() -> SIMD3<Float> {
      let z = float(-1, 1)
      let phi = float(-.pi, .pi)
      let r = max(0, 1 - z * z).squareRoot()
      return SIMD3(r * cos(phi), r * sin(phi), z)
    }
  }

  // MARK: - GPU

  private enum Integral: UInt32 {
    /// Midpoints of a grid in the sine of theta and phi.
    case grid
    /// The same grid jittered, with `across` spread evenly over -1...1 along every row.
    case uniform
    /// Directions from `scatter`, value over pdf, with `across` drawn anew for every sample.
    case scattered
  }

  /// The compiled header and kernels. Immutable after `init`, and Metal's objects are thread safe.
  private struct Gpu: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipelines: [String: MTLComputePipelineState]

    init(device: MTLDevice) throws {
      self.device = device
      queue = try XCTUnwrap(device.makeCommandQueue())
      var root = URL(fileURLWithPath: #filePath)
      for _ in 0..<3 { root.deleteLastPathComponent() }
      let header = try String(
        contentsOf: root.appendingPathComponent("Sources/MetalGraphicsRendering/Shaders/HairFibre.h"),
        encoding: .utf8)
      let source = header.replacingOccurrences(of: "#pragma once", with: "") + HairFibreTests.kernels
      let options = MTLCompileOptions()
      options.mathMode = .fast
      let library = try device.makeLibrary(source: source, options: options)
      var pipelines: [String: MTLComputePipelineState] = [:]
      for name in ["evaluateCases", "integrate", "histogram", "binChances"] {
        let function = try XCTUnwrap(library.makeFunction(name: name))
        pipelines[name] = try device.makeComputePipelineState(function: function)
      }
      self.pipelines = pipelines
    }

    func buffer<T>(_ values: [T]) throws -> MTLBuffer {
      try XCTUnwrap(values.withUnsafeBytes { bytes in
        bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
      })
    }

    /// A zeroed shared buffer.
    func buffer<T>(count: Int, of type: T.Type) throws -> MTLBuffer {
      let length = count * MemoryLayout<T>.stride
      let buffer = try XCTUnwrap(device.makeBuffer(length: length, options: .storageModeShared))
      memset(buffer.contents(), 0, length)
      return buffer
    }

    /// Runs one kernel to completion; `setup`, if given, is bound after `buffers`.
    func run(_ name: String, setup: UnsafeMutablePointer<Setup>? = nil, buffers: [MTLBuffer], threads: Int) throws {
      let pipeline = try XCTUnwrap(pipelines[name])
      let commands = try XCTUnwrap(queue.makeCommandBuffer())
      let encoder = try XCTUnwrap(commands.makeComputeCommandEncoder())
      encoder.setComputePipelineState(pipeline)
      for (index, buffer) in buffers.enumerated() { encoder.setBuffer(buffer, offset: 0, index: index) }
      if let setup { encoder.setBytes(setup, length: MemoryLayout<Setup>.stride, index: buffers.count) }
      encoder.dispatchThreads(
        MTLSize(width: threads, height: 1, depth: 1),
        threadsPerThreadgroup: MTLSize(width: min(64, pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
      encoder.endEncoding()
      commands.commit()
      commands.waitUntilCompleted()
      if let error = commands.error { throw error }
    }

    /// Value (x, y, z) and pdf (w) integrated over the sphere from `width * height` samples.
    func integrate(
      _ kind: Integral, fibre: Fibre, wo: SIMD3<Float>, width: Int, height: Int, seed: UInt32
    ) throws -> SIMD4<Double> {
      var setup = fibre.setup(wo: wo, a: UInt32(width), b: UInt32(height))
      setup.numbers.z = seed
      setup.numbers.w = kind.rawValue
      let rows = try buffer(count: height, of: SIMD4<Float>.self)
      try run("integrate", setup: &setup, buffers: [rows], threads: height)
      let sums = rows.contents().bindMemory(to: SIMD4<Float>.self, capacity: height)
      var total = SIMD4<Double>.zero
      for row in 0..<height { total += SIMD4<Double>(sums[row]) }
      let weight = kind == .scattered ? 1 : 4 * Double.pi
      return total * (weight / Double(width * height))
    }
  }

  private static let compiled: Result<Gpu, Error>? = MTLCreateSystemDefaultDevice().map { device in
    Result { try Gpu(device: device) }
  }

  private static func gpu() throws -> Gpu {
    guard let compiled else { throw XCTSkip("no Metal device") }
    return try compiled.get()
  }

  private static let kernels = """

    #include <metal_stdlib>
    using namespace metal;

    struct Setup { float4 absorbAcross; float4 shape; float4 wo; uint4 numbers; };

    static fibre::Fibre testFibre(float4 absorbAcross, float4 shape, float across) {
      return fibre::make(absorbAcross.xyz, across, shape.x, shape.y, shape.z, shape.w);
    }

    static float testRandom(thread uint& state) {
      state = state * 747796405u + 2891336453u;
      uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
      word = (word >> 22u) ^ word;
      return (float(word >> 8u) + 0.5f) * 0x1p-24f;
    }

    static uint testSeed(uint a, uint b) {
      uint state = a * 2654435761u + b * 40503u + 12345u;
      testRandom(state);
      state ^= b * 2246822519u;
      testRandom(state);
      return state;
    }

    static float3 testDirection(float x, float phi) {
      float around = sqrt(max(0.0f, 1.0f - x * x));
      return float3(x, around * cos(phi), around * sin(phi));
    }

    kernel void evaluateCases(device const float4* cases [[buffer(0)]], device float4* results [[buffer(1)]],
                              uint id [[thread_position_in_grid]]) {
      float4 absorbAcross = cases[id * 4], shape = cases[id * 4 + 1];
      float3 wo = cases[id * 4 + 2].xyz, wi = cases[id * 4 + 3].xyz;
      fibre::Fibre f = testFibre(absorbAcross, shape, absorbAcross.w);
      fibre::Way way = fibre::enter(f, wo);
      float pdf = 0;
      float3 value = fibre::evaluate(f, way, wo, wi, pdf);
      results[id] = float4(value, pdf);
    }

    kernel void integrate(device float4* rows [[buffer(0)]], constant Setup& setup [[buffer(1)]],
                          uint id [[thread_position_in_grid]]) {
      uint width = setup.numbers.x, height = setup.numbers.y, kind = setup.numbers.w;
      uint state = testSeed(id, setup.numbers.z);
      float offset = testRandom(state);
      float3 wo = setup.wo.xyz;
      float4 sum = 0;
      for (uint column = 0; column < width; column++) {
        float across = setup.absorbAcross.w;
        // A golden-ratio sequence along the row: far less noise than independent draws.
        if (kind == 1) across = fract(offset + float(column) * 0.618034f) * 2 - 1;
        if (kind == 2) across = testRandom(state) * 2 - 1;
        fibre::Fibre f = testFibre(setup.absorbAcross, setup.shape, across);
        fibre::Way way = fibre::enter(f, wo);
        float pdf = 0;
        if (kind == 2) {
          float pick = testRandom(state);
          float u0 = testRandom(state);
          float u1 = testRandom(state);
          float3 wi = fibre::scatter(f, way, wo, pick, float2(u0, u1));
          float3 value = fibre::evaluate(f, way, wo, wi, pdf);
          if (pdf > 0) sum += float4(value / pdf, 1);
        } else {
          float2 jitter = 0.5f;
          if (kind == 1) {
            // Inside the cell: a jitter at its very edge could round to sin theta = +-1.
            jitter.x = 0.001f + 0.998f * testRandom(state);
            jitter.y = testRandom(state);
          }
          float x = -1 + 2 * (float(id) + jitter.x) / float(height);
          float phi = M_PI_F * (-1 + 2 * (float(column) + jitter.y) / float(width));
          float3 value = fibre::evaluate(f, way, wo, testDirection(x, phi), pdf);
          sum += float4(value, pdf);
        }
      }
      rows[id] = sum;
    }

    // 16 bins in x = sin theta by 32 in phi, all of one area; numbers.x draws per thread.
    kernel void histogram(device atomic_uint* bins [[buffer(0)]], constant Setup& setup [[buffer(1)]],
                          uint id [[thread_position_in_grid]]) {
      uint state = testSeed(id, setup.numbers.y);
      float3 wo = setup.wo.xyz;
      fibre::Fibre f = testFibre(setup.absorbAcross, setup.shape, setup.absorbAcross.w);
      fibre::Way way = fibre::enter(f, wo);
      for (uint draw = 0; draw < setup.numbers.x; draw++) {
        float pick = testRandom(state);
        float u0 = testRandom(state);
        float u1 = testRandom(state);
        float3 wi = normalize(fibre::scatter(f, way, wo, pick, float2(u0, u1)));
        if (!all(isfinite(wi))) continue;
        int row = clamp(int((wi.x + 1) * 8), 0, 15);
        int column = clamp(int((atan2(wi.z, wi.y) / M_PI_F + 1) * 16), 0, 31);
        atomic_fetch_add_explicit(&bins[row * 32 + column], 1, memory_order_relaxed);
      }
    }

    // The pdf integrated over one bin of the histogram, from 64 by 64 midpoints.
    kernel void binChances(device float* chances [[buffer(0)]], constant Setup& setup [[buffer(1)]],
                           uint id [[thread_position_in_grid]]) {
      float3 wo = setup.wo.xyz;
      fibre::Fibre f = testFibre(setup.absorbAcross, setup.shape, setup.absorbAcross.w);
      fibre::Way way = fibre::enter(f, wo);
      float sum = 0;
      for (uint i = 0; i < 64; i++) {
        float x = -1 + (float(id / 32) + (float(i) + 0.5f) / 64) / 8;
        float row = 0;
        for (uint j = 0; j < 64; j++) {
          float phi = M_PI_F * (-1 + (float(id % 32) + (float(j) + 0.5f) / 64) / 16);
          float pdf = 0;
          fibre::evaluate(f, way, wo, testDirection(x, phi), pdf);
          row += pdf;
        }
        sum += row;
      }
      chances[id] = sum / 4096 * (4 * M_PI_F / 512);
    }
    """
}

/// pbrt-v4's `HairBxDF` (`src/pbrt/bxdfs.h` and `.cpp`), with pMax = 3, in double precision.
/// Directions: x along the hair, phi = atan2(z, y). `alpha` is in radians here.
private struct PbrtHair {
  let h: Double
  let eta: Double
  let absorb: SIMD3<Double>
  /// Longitudinal variance of each lobe.
  let v: SIMD4<Double>
  /// Azimuthal logistic scale.
  let s: Double
  /// sin and cos of alpha, 2 alpha and 4 alpha.
  let sin2k: SIMD3<Double>
  let cos2k: SIMD3<Double>

  init(h: Double, eta: Double, absorb: SIMD3<Double>, betaM: Double, betaN: Double, alpha: Double) {
    self.h = h
    self.eta = eta
    self.absorb = absorb
    let root = 0.726 * betaM + 0.812 * betaM * betaM + 3.7 * pow(betaM, 20)
    let v0 = root * root
    v = SIMD4(v0, 0.25 * v0, 4 * v0, 4 * v0)
    s = (Double.pi / 8).squareRoot() * (0.265 * betaN + 1.194 * betaN * betaN + 5.372 * pow(betaN, 22))
    var sines = SIMD3<Double>(sin(alpha), 0, 0)
    var cosines = SIMD3<Double>(Self.safeSqrt(1 - sines[0] * sines[0]), 0, 0)
    for i in 1..<3 {
      sines[i] = 2 * cosines[i - 1] * sines[i - 1]
      cosines[i] = cosines[i - 1] * cosines[i - 1] - sines[i - 1] * sines[i - 1]
    }
    sin2k = sines
    cos2k = cosines
  }

  /// pbrt's `f()` times |cos theta_i| (its `fsum` before the division) and its `PDF()`.
  func evaluate(wo: SIMD3<Double>, wi: SIMD3<Double>) -> (value: SIMD3<Double>, pdf: Double) {
    let sinO = wo.x
    let cosO = Self.safeSqrt(1 - sinO * sinO)
    let sinI = wi.x
    let cosI = Self.safeSqrt(1 - sinI * sinI)
    let phi = atan2(wi.z, wi.y) - atan2(wo.z, wo.y)
    let gammaO = Self.safeAsin(h)

    let sinT = sinO / eta
    let cosT = Self.safeSqrt(1 - sinT * sinT)
    let etap = Self.safeSqrt(eta * eta - sinO * sinO) / cosO
    let sinGammaT = h / etap
    let cosGammaT = Self.safeSqrt(1 - sinGammaT * sinGammaT)
    let gammaT = Self.safeAsin(sinGammaT)
    let path = 2 * cosGammaT / cosT
    let through = SIMD3(exp(-absorb.x * path), exp(-absorb.y * path), exp(-absorb.z * path))

    // Ap: what each lobe keeps.
    let fresnel = Self.fresnel(cosO * Self.safeSqrt(1 - h * h), eta)
    let a0 = SIMD3<Double>(repeating: fresnel)
    let a1 = through * ((1 - fresnel) * (1 - fresnel))
    let a2 = a1 * through * fresnel
    var rest = SIMD3<Double>.zero
    for channel in 0..<3 where 1 - through[channel] * fresnel != 0 {
      rest[channel] = a2[channel] * through[channel] * fresnel / (1 - through[channel] * fresnel)
    }
    let lobes = [a0, a1, a2, rest]
    let averages = lobes.map { ($0.x + $0.y + $0.z) / 3 }
    let sum = averages.reduce(0, +)

    var value = SIMD3<Double>.zero
    var pdf = 0.0
    for p in 0..<3 {
      let tilted: (sin: Double, cos: Double)
      switch p {
      case 0: tilted = (sinO * cos2k[1] - cosO * sin2k[1], cosO * cos2k[1] + sinO * sin2k[1])
      case 1: tilted = (sinO * cos2k[0] + cosO * sin2k[0], cosO * cos2k[0] - sinO * sin2k[0])
      default: tilted = (sinO * cos2k[2] + cosO * sin2k[2], cosO * cos2k[2] - sinO * sin2k[2])
      }
      let m = Self.longitudinal(cosI, abs(tilted.cos), sinI, tilted.sin, v[p])
      let n = azimuthal(phi, p, gammaO, gammaT)
      value += lobes[p] * (m * n)
      pdf += m * (averages[p] / sum) * n
    }
    let m = Self.longitudinal(cosI, cosO, sinI, sinO, v[3])
    value += lobes[3] * (m / (2 * .pi))
    pdf += m * (averages[3] / sum) / (2 * .pi)
    return (value, pdf)
  }

  /// `Mp`.
  private static func longitudinal(
    _ cosI: Double, _ cosO: Double, _ sinI: Double, _ sinO: Double, _ v: Double
  ) -> Double {
    let a = cosI * cosO / v
    let b = sinI * sinO / v
    if v <= 0.1 { return exp(logBessel(a) - b - 1 / v + 0.6931 + log(1 / (2 * v))) }
    return exp(-b) * bessel(a) / (sinh(1 / v) * 2 * v)
  }

  /// `I0`: ten terms of the series.
  private static func bessel(_ x: Double) -> Double {
    var value = 0.0
    var power = 1.0
    var factorial = 1.0
    var fours = 1.0
    for i in 0..<10 {
      if i > 1 { factorial *= Double(i) }
      value += power / (fours * factorial * factorial)
      power *= x * x
      fours *= 4
    }
    return value
  }

  /// `LogI0`.
  private static func logBessel(_ x: Double) -> Double {
    if x > 12 { return x + 0.5 * (-log(2 * .pi) + log(1 / x) + 1 / (8 * x)) }
    return log(bessel(x))
  }

  /// `Np`: the logistic trimmed to -pi...pi around the lobe's exit angle.
  private func azimuthal(_ phi: Double, _ p: Int, _ gammaO: Double, _ gammaT: Double) -> Double {
    var delta = phi - (2 * Double(p) * gammaT - 2 * gammaO + Double(p) * .pi)
    while delta > .pi { delta -= 2 * .pi }
    while delta < -.pi { delta += 2 * .pi }
    let e = exp(-abs(delta) / s)
    let logistic = e / (s * (1 + e) * (1 + e))
    return logistic / (1 / (1 + exp(-.pi / s)) - 1 / (1 + exp(.pi / s)))
  }

  /// `FrDielectric`, for a ray from outside.
  private static func fresnel(_ cosine: Double, _ eta: Double) -> Double {
    let cosI = min(max(cosine, 0), 1)
    let sin2T = (1 - cosI * cosI) / (eta * eta)
    if sin2T >= 1 { return 1 }
    let cosT = safeSqrt(1 - sin2T)
    let parallel = (eta * cosI - cosT) / (eta * cosI + cosT)
    let across = (cosI - eta * cosT) / (cosI + eta * cosT)
    return (parallel * parallel + across * across) / 2
  }

  private static func safeSqrt(_ x: Double) -> Double { max(0, x).squareRoot() }
  private static func safeAsin(_ x: Double) -> Double { asin(min(max(x, -1), 1)) }
}
