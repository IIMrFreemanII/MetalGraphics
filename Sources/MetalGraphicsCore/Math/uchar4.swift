public typealias uchar4 = SIMD4<UInt8>
public typealias Color = uchar4

public extension uchar4 {
  static package let transparent = uchar4(0, 0, 0, 0)
  static package let red = uchar4(255, 0, 0, 255)
  static package let green = uchar4(0, 255, 0, 255)
  static package let blue = uchar4(0, 0, 255, 255)
  static package let black = uchar4(0, 0, 0, 255)
  static package let gray = uchar4(127, 127, 127, 255)
  static package let lightGray = uchar4(150, 150, 150, 255)
  static package let white = uchar4(255, 255, 255, 255)

  package var r: UInt8 {
    get { x }
    set { x = newValue }
  }

  package var g: UInt8 {
    get { y }
    set { y = newValue }
  }

  package var b: UInt8 {
    get { z }
    set { z = newValue }
  }

  package var a: UInt8 {
    get { w }
    set { w = newValue }
  }
}
