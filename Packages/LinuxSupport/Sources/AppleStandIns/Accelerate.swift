#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The parts of `Accelerate` that the sound code uses, packed and scaled as Apple's.
public typealias vDSP_Length = UInt
public typealias vDSP_Stride = Int
public typealias FFTRadix = Int32
public typealias FFTDirection = Int32
public typealias FFTSetup = OpaquePointer
public typealias FFTSetupD = OpaquePointer
public typealias vDSP_DFT_Setup = OpaquePointer
public let kFFTRadix2 = 0
public let kFFTDirection_Forward = 1

public struct DSPComplex: Sendable {
  public var real, imag: Float
  public init(real: Float, imag: Float) { (self.real, self.imag) = (real, imag) }
}
@safe public struct DSPSplitComplex {
  public var realp, imagp: UnsafeMutablePointer<Float>
  public init(realp: UnsafeMutablePointer<Float>, imagp: UnsafeMutablePointer<Float>) { unsafe (self.realp, self.imagp) = (realp, imagp) }
}
@safe public struct DSPDoubleSplitComplex {
  public var realp, imagp: UnsafeMutablePointer<Double>
  public init(realp: UnsafeMutablePointer<Double>, imagp: UnsafeMutablePointer<Double>) { unsafe (self.realp, self.imagp) = (realp, imagp) }
}

// MARK: - Real FFT of a power of two, in place

public func vDSP_create_fftsetup(_ log2n: vDSP_Length, _ radix: FFTRadix) -> FFTSetup? { unsafe FFTPlan<Float>.make(log2n) }
public func vDSP_create_fftsetupD(_ log2n: vDSP_Length, _ radix: FFTRadix) -> FFTSetupD? { unsafe FFTPlan<Double>.make(log2n) }
public func vDSP_destroy_fftsetup(_ setup: FFTSetup) { unsafe Unmanaged<FFTPlan<Float>>.fromOpaque(UnsafeRawPointer(setup)).release() }
public func vDSP_destroy_fftsetupD(_ setup: FFTSetupD) { unsafe Unmanaged<FFTPlan<Double>>.fromOpaque(UnsafeRawPointer(setup)).release() }

public func vDSP_fft_zrip(_ setup: FFTSetup, _ c: UnsafePointer<DSPSplitComplex>, _ ic: vDSP_Stride, _ log2n: vDSP_Length, _ direction: FFTDirection) {
  precondition(direction == FFTDirection(kFFTDirection_Forward), "Only the forward transform is here.")
  let plan = unsafe Unmanaged<FFTPlan<Float>>.fromOpaque(UnsafeRawPointer(setup)).takeUnretainedValue()
  unsafe plan.real(c.pointee.realp, c.pointee.imagp, stride: ic, log2n: Int(log2n))
}
public func vDSP_fft_zripD(_ setup: FFTSetupD, _ c: UnsafePointer<DSPDoubleSplitComplex>, _ ic: vDSP_Stride, _ log2n: vDSP_Length, _ direction: FFTDirection) {
  precondition(direction == FFTDirection(kFFTDirection_Forward), "Only the forward transform is here.")
  let plan = unsafe Unmanaged<FFTPlan<Double>>.fromOpaque(UnsafeRawPointer(setup)).takeUnretainedValue()
  unsafe plan.real(c.pointee.realp, c.pointee.imagp, stride: ic, log2n: Int(log2n))
}

/// e^(-2πik/n) for k below `count`.
private func turns<T: BinaryFloatingPoint>(_ n: Int, _ count: Int) -> (re: [T], im: [T]) {
  var re = [T](repeating: 0, count: count), im = re
  for k in 0..<count {
    let angle = -2 * Double.pi * Double(k) / Double(n)
    re[k] = T(cos(angle))
    im[k] = T(sin(angle))
  }
  return (re, im)
}

/// The complex transform of `n` = a power of two numbers, iterative. `w` are the turns of `size` ≥ `n`.
private func transform<T: BinaryFloatingPoint>(_ re: UnsafeMutablePointer<T>, _ im: UnsafeMutablePointer<T>, _ n: Int, _ w: (re: [T], im: [T]), size: Int) {
  var j = 0
  for i in 1..<max(1, n) {
    var bit = n >> 1
    while j & bit != 0 {
      j ^= bit
      bit >>= 1
    }
    j |= bit
    if i < j {
      unsafe swap(&re[i], &re[j])
      unsafe swap(&im[i], &im[j])
    }
  }
  var half = 1
  while half < n {
    let step = size / (2 * half)
    for start in stride(from: 0, to: n, by: 2 * half) {
      for k in 0..<half {
        let a = start + k, b = a + half, c = w.re[k * step], s = w.im[k * step]
        let x = unsafe re[b] * c - im[b] * s, y = unsafe re[b] * s + im[b] * c
        unsafe (re[b], im[b]) = (re[a] - x, im[a] - y)
        unsafe (re[a], im[a]) = (re[a] + x, im[a] + y)
      }
    }
    half *= 2
  }
}

private final class FFTPlan<T: BinaryFloatingPoint> {
  private let size: Int
  private let w: (re: [T], im: [T])

  private init(_ log2n: Int) {
    size = 1 << log2n
    w = turns(size, max(1, size / 2))
  }

  static func make(_ log2n: vDSP_Length) -> OpaquePointer? {
    guard log2n <= 30 else { return nil }
    return unsafe OpaquePointer(Unmanaged.passRetained(FFTPlan(Int(log2n))).toOpaque())
  }

  /// Twice the transform of the 2m real numbers whose even ones are `re` and odd ones `im`. The bin at half the rate, which is real, stands beside the one at 0.
  func real(_ re: UnsafeMutablePointer<T>, _ im: UnsafeMutablePointer<T>, stride: Int, log2n: Int) {
    let n = 1 << log2n, m = n / 2
    precondition(log2n >= 1 && n <= size, "The setup is for shorter transforms.")
    withUnsafeTemporaryAllocation(of: T.self, capacity: 2 * m) { scratch in
      let x = scratch.baseAddress!, y = unsafe x + m
      for i in 0..<m { unsafe (x[i], y[i]) = (re[i * stride], im[i * stride]) }
      unsafe transform(x, y, m, w, size: size)
      unsafe (re[0], im[0]) = (2 * (x[0] + y[0]), 2 * (x[0] - y[0]))
      let step = size / n
      for k in 1..<max(1, m) {
        // The even numbers' transform is the sum of the bins k and m-k mirrored, the odd numbers' their difference.
        let ar = unsafe x[k] + x[m - k], ai = unsafe y[k] - y[m - k], br = unsafe x[k] - x[m - k], bi = unsafe y[k] + y[m - k]
        let c = w.re[k * step], s = w.im[k * step]
        unsafe (re[k * stride], im[k * stride]) = (ar + bi * c + br * s, ai - br * c + bi * s)
      }
    }
  }
}

// MARK: - Inverse real DFT of f · 2ⁿ numbers, f = 1, 3, 5 or 15

public enum vDSP_DFT_Direction: Int32, Sendable { case FORWARD = 1, INVERSE = -1 }

private final class DFTPlan {
  /// Complex numbers, `parts` times `power`.
  let count: Int, parts: Int, power: Int
  let whole: (re: [Float], im: [Float]), own: (re: [Float], im: [Float]), pairs: (re: [Float], im: [Float])

  init(_ length: Int, parts: Int) {
    count = length / 2
    self.parts = parts
    power = count / parts
    whole = turns(length, count)
    own = turns(count, count)
    pairs = turns(power, max(1, power / 2))
  }
}

public func vDSP_DFT_zrop_CreateSetup(_ previous: vDSP_DFT_Setup?, _ length: vDSP_Length, _ direction: vDSP_DFT_Direction) -> vDSP_DFT_Setup? {
  guard direction == .INVERSE, length >= 16, length <= 1 << 30 else { return nil }
  let n = Int(length), two = n.trailingZeroBitCount, parts = n >> two
  // Apple's takes f · 2ⁿ with n of 4 or more.
  guard two >= 4, [1, 3, 5, 15].contains(parts) else { return nil }
  return unsafe OpaquePointer(Unmanaged.passRetained(DFTPlan(n, parts: parts)).toOpaque())
}
public func vDSP_DFT_DestroySetup(_ setup: vDSP_DFT_Setup?) {
  if let setup = unsafe setup { unsafe Unmanaged<DFTPlan>.fromOpaque(UnsafeRawPointer(setup)).release() }
}

/// From the spectrum (the bin at half the rate beside the one at 0) to the even and the odd samples, not scaled.
public func vDSP_DFT_Execute(
  _ setup: vDSP_DFT_Setup, _ ir: UnsafePointer<Float>, _ ii: UnsafePointer<Float>, _ or: UnsafeMutablePointer<Float>, _ oi: UnsafeMutablePointer<Float>
) {
  let plan = unsafe Unmanaged<DFTPlan>.fromOpaque(UnsafeRawPointer(setup)).takeUnretainedValue()
  let n = plan.count, f = plan.parts, m = plan.power
  var re = [Float](repeating: 0, count: n), im = re
  (re[0], im[0]) = unsafe (ir[0] + ii[0], ir[0] - ii[0])
  for k in 1..<n {
    let ar = unsafe ir[k] + ir[n - k], ai = unsafe ii[k] - ii[n - k], br = unsafe ir[k] - ir[n - k], bi = unsafe ii[k] + ii[n - k]
    let c = plan.whole.re[k], s = -plan.whole.im[k]
    (re[k], im[k]) = (ar - br * s - bi * c, ai + br * c - bi * s)
  }
  // Backwards is forwards with the two parts changed round. First every f-th number by itself, then the f together.
  var x = [Float](repeating: 0, count: n), y = x
  for r in 0..<f {
    for j in 0..<m { (x[r * m + j], y[r * m + j]) = (im[j * f + r], re[j * f + r]) }
    x.withUnsafeMutableBufferPointer { x in
      y.withUnsafeMutableBufferPointer { y in unsafe transform(x.baseAddress! + r * m, y.baseAddress! + r * m, m, plan.pairs, size: m) }
    }
  }
  for k in 0..<n {
    var sumR: Float = 0, sumI: Float = 0
    for r in 0..<f {
      let at = r * m + k % m, t = r * k % n, c = plan.own.re[t], s = plan.own.im[t]
      sumR += x[at] * c - y[at] * s
      sumI += x[at] * s + y[at] * c
    }
    unsafe (or[k], oi[k]) = (sumI, sumR)
  }
}

// MARK: - Vectors

public func vDSP_ctoz(_ c: UnsafePointer<DSPComplex>, _ ic: vDSP_Stride, _ z: UnsafePointer<DSPSplitComplex>, _ iz: vDSP_Stride, _ n: vDSP_Length) {
  // `ic` counts floats, two to a number.
  for i in 0..<Int(n) { unsafe (z.pointee.realp[i * iz], z.pointee.imagp[i * iz]) = (c[i * ic / 2].real, c[i * ic / 2].imag) }
}
public func vDSP_vmul(
  _ a: UnsafePointer<Float>, _ ia: vDSP_Stride, _ b: UnsafePointer<Float>, _ ib: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length
) {
  for i in 0..<Int(n) { unsafe c[i * ic] = a[i * ia] * b[i * ib] }
}
public func vDSP_zvmags(_ a: UnsafePointer<DSPSplitComplex>, _ ia: vDSP_Stride, _ c: UnsafeMutablePointer<Float>, _ ic: vDSP_Stride, _ n: vDSP_Length) {
  for i in 0..<Int(n) {
    let re = unsafe a.pointee.realp[i * ia], im = unsafe a.pointee.imagp[i * ia]
    unsafe c[i * ic] = re * re + im * im
  }
}

public enum vDSP {
  public enum WindowSequence: Sendable { case hanningNormalized }

  private static func sum<T: BinaryFloatingPoint>(_ values: [T], _ of: (T) -> T) -> T {
    // In four sums, as the last digits of one long sum wander.
    var sums = SIMD4<Double>()
    for (i, v) in values.enumerated() { sums[i & 3] += Double(of(v)) }
    return T(sums.sum())
  }
  public static func mean(_ v: [Float]) -> Float { sum(v) { $0 } / Float(v.count) }
  public static func mean(_ v: [Double]) -> Double { sum(v) { $0 } / Double(v.count) }
  public static func meanSquare(_ v: [Float]) -> Float { sum(v) { $0 * $0 } / Float(v.count) }
  public static func meanSquare(_ v: [Double]) -> Double { sum(v) { $0 * $0 } / Double(v.count) }
  public static func floatToDouble(_ v: [Float]) -> [Double] { v.map(Double.init) }
  public static func add(_ scalar: Double, _ v: [Double]) -> [Double] { v.map { $0 + scalar } }
  public static func multiply(_ scalar: Float, _ v: [Float]) -> [Float] { v.map { $0 * scalar } }

  /// Hann's window with a mean square of 1. Of a half window only the first half is filled.
  public static func window<T: BinaryFloatingPoint>(ofType: T.Type, usingSequence: WindowSequence, count: Int, isHalfWindow: Bool) -> [T] {
    var all = [T](repeating: 0, count: count)
    let scale = (2.0 / 3).squareRoot()
    for i in 0..<(isHalfWindow ? (count + 1) / 2 : count) { all[i] = T(scale * (1 - cos(2 * .pi * Double(i) / Double(count)))) }
    return all
  }
}
