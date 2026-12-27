#if canImport(Darwin)
import Accelerate
#endif
import AppleStandIns
import Foundation
import Testing

/// The largest difference, of the largest number.
private func apart<T: BinaryFloatingPoint>(_ a: [T], _ b: [T]) -> Double {
  guard a.count == b.count else { return .infinity }
  let largest = b.reduce(1e-30) { max($0, abs(Double($1))) }
  return zip(a, b).reduce(0) { max($0, abs(Double($1.0) - Double($1.1))) } / largest
}

private func numbers(_ n: Int, _ random: inout Random) -> [Float] { (0..<n).map { _ in Float.random(in: -1...1, using: &random) } }

@Suite struct FixedTransforms {
  @Test func realOfFour() {
    var re: [Float] = [1, 3], im: [Float] = [2, 4]
    let setup = AppleStandIns.vDSP_create_fftsetup(2, AppleStandIns.FFTRadix(AppleStandIns.kFFTRadix2))!
    re.withUnsafeMutableBufferPointer { r in
      im.withUnsafeMutableBufferPointer { i in
        var split = AppleStandIns.DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
        AppleStandIns.vDSP_fft_zrip(setup, &split, 1, 2, AppleStandIns.FFTDirection(AppleStandIns.kFFTDirection_Forward))
      }
    }
    AppleStandIns.vDSP_destroy_fftsetup(setup)
    // Twice (10, -2 + 2i, -2): the last beside the first.
    #expect(re == [20, -4] && im == [-4, 4])
  }
  @Test func backwards() {
    let setup = AppleStandIns.vDSP_DFT_zrop_CreateSetup(nil, 48, .INVERSE)!
    var re = [Float](repeating: 0, count: 24), im = re, even = re, odd = re
    re[0] = 1
    AppleStandIns.vDSP_DFT_Execute(setup, re, im, &even, &odd)
    #expect(even.allSatisfy { abs($0 - 1) < 1e-5 } && odd.allSatisfy { abs($0 - 1) < 1e-5 })
    AppleStandIns.vDSP_DFT_DestroySetup(setup)
    #expect(AppleStandIns.vDSP_DFT_zrop_CreateSetup(nil, 8, .INVERSE) == nil && AppleStandIns.vDSP_DFT_zrop_CreateSetup(nil, 112, .INVERSE) == nil)
  }
  @Test func window() {
    let w: [Float] = AppleStandIns.vDSP.window(ofType: Float.self, usingSequence: .hanningNormalized, count: 1024, isHalfWindow: false)
    #expect(abs(AppleStandIns.vDSP.meanSquare(w) - 1) < 1e-5 && w[0] == 0)
  }
}

#if canImport(Darwin)
@Suite struct TransformsAsApples {
  @Test(arguments: 1...14) func floats(_ log: Int) {
    var random = Random(UInt64(log))
    let half = 1 << (log - 1), re = numbers(half, &random), im = numbers(half, &random)
    var (a, b, c, d) = (re, im, re, im)
    let theirs = Accelerate.vDSP_create_fftsetup(14, Accelerate.FFTRadix(Accelerate.kFFTRadix2))!
    let ours = AppleStandIns.vDSP_create_fftsetup(14, AppleStandIns.FFTRadix(AppleStandIns.kFFTRadix2))!
    defer {
      Accelerate.vDSP_destroy_fftsetup(theirs)
      AppleStandIns.vDSP_destroy_fftsetup(ours)
    }
    a.withUnsafeMutableBufferPointer { r in
      b.withUnsafeMutableBufferPointer { i in
        var split = Accelerate.DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
        Accelerate.vDSP_fft_zrip(theirs, &split, 1, vDSP_Length(log), Accelerate.FFTDirection(Accelerate.kFFTDirection_Forward))
      }
    }
    c.withUnsafeMutableBufferPointer { r in
      d.withUnsafeMutableBufferPointer { i in
        var split = AppleStandIns.DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
        AppleStandIns.vDSP_fft_zrip(ours, &split, 1, AppleStandIns.vDSP_Length(log), AppleStandIns.FFTDirection(AppleStandIns.kFFTDirection_Forward))
      }
    }
    #expect(apart(c, a) < 1e-5 && apart(d, b) < 1e-5)
  }

  @Test(arguments: 1...14) func doubles(_ log: Int) {
    var random = Random(UInt64(log))
    let half = 1 << (log - 1), re = numbers(half, &random).map(Double.init), im = numbers(half, &random).map(Double.init)
    var (a, b, c, d) = (re, im, re, im)
    let theirs = Accelerate.vDSP_create_fftsetupD(vDSP_Length(log), Accelerate.FFTRadix(Accelerate.kFFTRadix2))!
    let ours = AppleStandIns.vDSP_create_fftsetupD(AppleStandIns.vDSP_Length(log), AppleStandIns.FFTRadix(AppleStandIns.kFFTRadix2))!
    defer {
      Accelerate.vDSP_destroy_fftsetupD(theirs)
      AppleStandIns.vDSP_destroy_fftsetupD(ours)
    }
    a.withUnsafeMutableBufferPointer { r in
      b.withUnsafeMutableBufferPointer { i in
        var split = Accelerate.DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
        Accelerate.vDSP_fft_zripD(theirs, &split, 1, vDSP_Length(log), Accelerate.FFTDirection(Accelerate.kFFTDirection_Forward))
      }
    }
    c.withUnsafeMutableBufferPointer { r in
      d.withUnsafeMutableBufferPointer { i in
        var split = AppleStandIns.DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
        AppleStandIns.vDSP_fft_zripD(ours, &split, 1, AppleStandIns.vDSP_Length(log), AppleStandIns.FFTDirection(AppleStandIns.kFFTDirection_Forward))
      }
    }
    #expect(apart(c, a) < 1e-12 && apart(d, b) < 1e-12)
  }

  @Test(arguments: [16, 48, 80, 240, 1024, 262_144, 245_760, 196_608, 163_840]) func inverseDFT(_ count: Int) {
    var random = Random(UInt64(count))
    let re = numbers(count / 2, &random), im = numbers(count / 2, &random)
    var (a, b, c, d) = (re, im, re, im)
    let theirs = Accelerate.vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(count), .INVERSE)!
    let ours = AppleStandIns.vDSP_DFT_zrop_CreateSetup(nil, AppleStandIns.vDSP_Length(count), .INVERSE)!
    Accelerate.vDSP_DFT_Execute(theirs, re, im, &a, &b)
    AppleStandIns.vDSP_DFT_Execute(ours, re, im, &c, &d)
    Accelerate.vDSP_DFT_DestroySetup(theirs)
    AppleStandIns.vDSP_DFT_DestroySetup(ours)
    #expect(apart(c, a) < 1e-5 && apart(d, b) < 1e-5)
  }

  @Test func vectors() {
    var random = Random(9)
    for count in [1, 2, 7, 100, 8192] {
      let a = numbers(count, &random), b = numbers(count, &random), wide = a.map(Double.init)
      var x = a, y = a
      Accelerate.vDSP_vmul(a, 1, b, 1, &x, 1, vDSP_Length(count))
      AppleStandIns.vDSP_vmul(a, 1, b, 1, &y, 1, AppleStandIns.vDSP_Length(count))
      #expect(x == y)
      #expect(abs(AppleStandIns.vDSP.meanSquare(a) - Accelerate.vDSP.meanSquare(a)) < 1e-5)
      #expect(abs(AppleStandIns.vDSP.meanSquare(wide) - Accelerate.vDSP.meanSquare(wide)) < 1e-12)
      #expect(abs(AppleStandIns.vDSP.mean(wide) - Accelerate.vDSP.mean(wide)) < 1e-12)
      #expect(AppleStandIns.vDSP.floatToDouble(a) == Accelerate.vDSP.floatToDouble(a))
      #expect(AppleStandIns.vDSP.add(0.3, wide) == Accelerate.vDSP.add(0.3, wide))
      #expect(AppleStandIns.vDSP.multiply(0.3, a) == Accelerate.vDSP.multiply(0.3, a))
    }
    for count in [8, 9, 8192] {
      // Apple's fills all of a long half window; the library asks for none.
      for half in count > 100 ? [false] : [false, true] {
        let theirs = Accelerate.vDSP.window(ofType: Float.self, usingSequence: .hanningNormalized, count: count, isHalfWindow: half)
        let ours = AppleStandIns.vDSP.window(ofType: Float.self, usingSequence: .hanningNormalized, count: count, isHalfWindow: half)
        #expect(apart(ours, theirs) < 1e-5, "\(count) \(half)")
      }
    }
  }

  @Test func complexNumbers() {
    var random = Random(10)
    let all = numbers(64, &random)
    var (a, b, c, d) = ([Float](repeating: 0, count: 32), [Float](repeating: 0, count: 32), [Float](repeating: 0, count: 32), [Float](repeating: 0, count: 32))
    var (m, n) = (a, a)
    all.withUnsafeBufferPointer { p in
      a.withUnsafeMutableBufferPointer { r in
        b.withUnsafeMutableBufferPointer { i in
          var split = Accelerate.DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
          p.baseAddress!.withMemoryRebound(to: Accelerate.DSPComplex.self, capacity: 32) { Accelerate.vDSP_ctoz($0, 2, &split, 1, 32) }
          Accelerate.vDSP_zvmags(&split, 1, &m, 1, 32)
        }
      }
      c.withUnsafeMutableBufferPointer { r in
        d.withUnsafeMutableBufferPointer { i in
          var split = AppleStandIns.DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
          p.baseAddress!.withMemoryRebound(to: AppleStandIns.DSPComplex.self, capacity: 32) { AppleStandIns.vDSP_ctoz($0, 2, &split, 1, 32) }
          AppleStandIns.vDSP_zvmags(&split, 1, &n, 1, 32)
        }
      }
    }
    #expect(a == c && b == d && apart(n, m) < 1e-6)
  }
}
#endif
