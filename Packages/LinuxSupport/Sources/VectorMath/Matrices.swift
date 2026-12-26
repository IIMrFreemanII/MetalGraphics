// Square matrices as Apple's: columns, one after the other in memory, so that they go to a kernel or a shader as they are.
// Vectors are made as `Column(x, y)` here and not as `[x, y]`, which in generic code makes an array first and takes ten times as long.

@frozen public struct Matrix2x2<S: VectorScalar>: Equatable, Sendable {
  public typealias Column = SIMD2<S>
  public var columns: (Column, Column)
  @inlinable @inline(__always) public init(columns: (Column, Column)) { self.columns = columns }
  @inlinable @inline(__always) public init(_ a: Column, _ b: Column) { columns = (a, b) }
  @inlinable public init(diagonal d: Column) { self.init(Column(d.x, 0), Column(0, d.y)) }
  @inlinable public init(_ columns: [Column]) { precondition(columns.count == 2); self.init(columns[0], columns[1]) }
  @inlinable @inline(__always) public var transpose: Self { Self(Column(columns.0.x, columns.1.x), Column(columns.0.y, columns.1.y)) }
  @inlinable @inline(__always) public var determinant: S { columns.0.x * columns.1.y - columns.0.y * columns.1.x }
  @inlinable @inline(__always) public var inverse: Self { Self(Column(columns.1.y, -columns.0.y), Column(-columns.1.x, columns.0.x)) * (1 / determinant) }
  @inlinable @inline(__always) public static func * (m: Self, v: Column) -> Column { m.columns.0 * v.x + m.columns.1 * v.y }
  @inlinable @inline(__always) public static func * (v: Column, m: Self) -> Column { Column(simd_dot(v, m.columns.0), simd_dot(v, m.columns.1)) }
}

@frozen public struct Matrix3x3<S: VectorScalar>: Equatable, Sendable {
  public typealias Column = SIMD3<S>
  public var columns: (Column, Column, Column)
  @inlinable @inline(__always) public init(columns: (Column, Column, Column)) { self.columns = columns }
  @inlinable @inline(__always) public init(_ a: Column, _ b: Column, _ c: Column) { columns = (a, b, c) }
  @inlinable public init(diagonal d: Column) { self.init(Column(d.x, 0, 0), Column(0, d.y, 0), Column(0, 0, d.z)) }
  @inlinable public init(_ columns: [Column]) { precondition(columns.count == 3); self.init(columns[0], columns[1], columns[2]) }
  /// The turn of a quaternion of length one.
  @inlinable @inline(__always) public init(_ q: Quaternion<S>) {
    let v = q.vector, two = v + v, x = v.x * two, y = v.y * two, z = v.z * two, w = v.w * two
    self.init(Column(1 - (y.y + z.z), x.y + w.z, x.z - w.y), Column(x.y - w.z, 1 - (x.x + z.z), y.z + w.x), Column(x.z + w.y, y.z - w.x, 1 - (x.x + y.y)))
  }
  @inlinable @inline(__always) public var transpose: Self {
    let (a, b, c) = columns
    return Self(Column(a.x, b.x, c.x), Column(a.y, b.y, c.y), Column(a.z, b.z, c.z))
  }
  @inlinable @inline(__always) public var determinant: S { simd_dot(columns.0, simd_cross(columns.1, columns.2)) }
  @inlinable @inline(__always) public var inverse: Self {
    let (a, b, c) = columns, first = simd_cross(b, c)
    return Self(first, simd_cross(c, a), simd_cross(a, b)).transpose * (1 / simd_dot(a, first))
  }
  @inlinable @inline(__always) public static func * (m: Self, v: Column) -> Column { S.transform(m, v) }
  @inlinable @inline(__always) public static func * (v: Column, m: Self) -> Column { Column(simd_dot(v, m.columns.0), simd_dot(v, m.columns.1), simd_dot(v, m.columns.2)) }
}

@frozen public struct Matrix4x4<S: VectorScalar>: Equatable, Sendable {
  public typealias Column = SIMD4<S>
  public var columns: (Column, Column, Column, Column)
  @inlinable @inline(__always) public init(columns: (Column, Column, Column, Column)) { self.columns = columns }
  @inlinable @inline(__always) public init(_ a: Column, _ b: Column, _ c: Column, _ d: Column) { columns = (a, b, c, d) }
  @inlinable public init(diagonal d: Column) { self.init(Column(d.x, 0, 0, 0), Column(0, d.y, 0, 0), Column(0, 0, d.z, 0), Column(0, 0, 0, d.w)) }
  @inlinable public init(_ columns: [Column]) { precondition(columns.count == 4); self.init(columns[0], columns[1], columns[2], columns[3]) }
  /// The turn of a quaternion of length one.
  @inlinable @inline(__always) public init(_ q: Quaternion<S>) {
    let m = Matrix3x3(q).columns
    self.init(Column(m.0, 0), Column(m.1, 0), Column(m.2, 0), Column(0, 0, 0, 1))
  }
  @inlinable @inline(__always) static func three(_ v: Column) -> SIMD3<S> { SIMD3(v.x, v.y, v.z) }
  @inlinable @inline(__always) public var transpose: Self { S.transpose(self) }
  @inlinable @inline(__always) public var inverse: Self { S.inverse(self) }
  /// Of two cross products and two differences (E. Lengyel, Foundations of Game Engine Development 1, 1.7.5).
  @inlinable @inline(__always) public var determinant: S {
    let (a, b, c, d) = (Self.three(columns.0), Self.three(columns.1), Self.three(columns.2), Self.three(columns.3))
    return simd_dot(simd_cross(a, b), c * columns.3.w - d * columns.2.w) + simd_dot(simd_cross(c, d), a * columns.1.w - b * columns.0.w)
  }
  @inlinable @inline(__always) public static func * (m: Self, v: Column) -> Column { S.transform(m, v) }
  @inlinable @inline(__always) public static func * (v: Column, m: Self) -> Column {
    Column(simd_dot(v, m.columns.0), simd_dot(v, m.columns.1), simd_dot(v, m.columns.2), simd_dot(v, m.columns.3))
  }
}

// MARK: What all three have

public protocol SquareMatrix<S>: Equatable, Sendable, CustomStringConvertible {
  associatedtype S: VectorScalar
  associatedtype Column: SIMD where Column.Scalar == S
  init(diagonal: Column)
  static var size: Int { get }
  /// Every column of a new one from the same column of `a` and `b`.
  static func each(_ a: Self, _ b: Self, _ make: (Column, Column) -> Column) -> Self
  subscript(column: Int) -> Column { get set }
  var transpose: Self { get }
  var inverse: Self { get }
  var determinant: S { get }
  static func * (m: Self, v: Column) -> Column
  static func * (v: Column, m: Self) -> Column
}
extension Matrix2x2: SquareMatrix {
  @inlinable public static var size: Int { 2 }
  @inlinable @inline(__always) public static func each(_ a: Self, _ b: Self, _ make: (Column, Column) -> Column) -> Self { Self(make(a.columns.0, b.columns.0), make(a.columns.1, b.columns.1)) }
  @inlinable @inline(__always) public static func == (a: Self, b: Self) -> Bool { a.columns.0 == b.columns.0 && a.columns.1 == b.columns.1 }
  @inlinable public subscript(column: Int) -> Column {
    get { switch column { case 0: columns.0; case 1: columns.1; default: preconditionFailure("A 2x2 matrix has no column \(column).") } }
    set { switch column { case 0: columns.0 = newValue; case 1: columns.1 = newValue; default: preconditionFailure("A 2x2 matrix has no column \(column).") } }
  }
}
extension Matrix3x3: SquareMatrix {
  @inlinable public static var size: Int { 3 }
  @inlinable @inline(__always) public static func each(_ a: Self, _ b: Self, _ make: (Column, Column) -> Column) -> Self {
    Self(make(a.columns.0, b.columns.0), make(a.columns.1, b.columns.1), make(a.columns.2, b.columns.2))
  }
  @inlinable @inline(__always) public static func == (a: Self, b: Self) -> Bool { a.columns.0 == b.columns.0 && a.columns.1 == b.columns.1 && a.columns.2 == b.columns.2 }
  @inlinable public subscript(column: Int) -> Column {
    get { switch column { case 0: columns.0; case 1: columns.1; case 2: columns.2; default: preconditionFailure("A 3x3 matrix has no column \(column).") } }
    set {
      switch column { case 0: columns.0 = newValue; case 1: columns.1 = newValue; case 2: columns.2 = newValue; default: preconditionFailure("A 3x3 matrix has no column \(column).") }
    }
  }
}
extension Matrix4x4: SquareMatrix {
  @inlinable public static var size: Int { 4 }
  @inlinable @inline(__always) public static func each(_ a: Self, _ b: Self, _ make: (Column, Column) -> Column) -> Self {
    Self(make(a.columns.0, b.columns.0), make(a.columns.1, b.columns.1), make(a.columns.2, b.columns.2), make(a.columns.3, b.columns.3))
  }
  @inlinable @inline(__always) public static func == (a: Self, b: Self) -> Bool {
    a.columns.0 == b.columns.0 && a.columns.1 == b.columns.1 && a.columns.2 == b.columns.2 && a.columns.3 == b.columns.3
  }
  @inlinable public subscript(column: Int) -> Column {
    get { switch column { case 0: columns.0; case 1: columns.1; case 2: columns.2; case 3: columns.3; default: preconditionFailure("A 4x4 matrix has no column \(column).") } }
    set {
      switch column {
      case 0: columns.0 = newValue; case 1: columns.1 = newValue; case 2: columns.2 = newValue; case 3: columns.3 = newValue
      default: preconditionFailure("A 4x4 matrix has no column \(column).")
      }
    }
  }
}
extension SquareMatrix {
  @inlinable public init() { self.init(diagonal: .zero) }
  /// `scale` along the diagonal, and zero elsewhere.
  @inlinable public init(_ scale: S) { self.init(diagonal: Column(repeating: scale)) }
  @inlinable public init(rows: [Column]) {
    self.init()
    precondition(rows.count == Self.size)
    for i in 0..<Self.size { self[i] = rows[i] }
    self = transpose
  }
  @inlinable public subscript(column: Int, row: Int) -> S {
    get { self[column][row] }
    set { self[column][row] = newValue }
  }
  @inlinable @inline(__always) public static func * (a: Self, b: Self) -> Self { each(b, b) { column, _ in a * column } }
  @inlinable @inline(__always) public static func + (a: Self, b: Self) -> Self { each(a, b) { $0 + $1 } }
  @inlinable @inline(__always) public static func - (a: Self, b: Self) -> Self { each(a, b) { $0 - $1 } }
  @inlinable @inline(__always) public static prefix func - (a: Self) -> Self { each(a, a) { column, _ in -column } }
  @inlinable @inline(__always) public static func * (a: Self, s: S) -> Self { each(a, a) { column, _ in column * s } }
  @inlinable @inline(__always) public static func * (s: S, a: Self) -> Self { a * s }
  @inlinable @inline(__always) public static func *= (a: inout Self, b: Self) { a = a * b }
  @inlinable @inline(__always) public static func *= (a: inout Self, s: S) { a = a * s }
  @inlinable @inline(__always) public static func += (a: inout Self, b: Self) { a = a + b }
  @inlinable @inline(__always) public static func -= (a: inout Self, b: Self) { a = a - b }
  public var description: String { "\(Self.size)x\(Self.size)[" + (0..<Self.size).map { "\(self[$0])" }.joined(separator: ", ") + "]" }
}

public typealias simd_float2x2 = Matrix2x2<Float>
public typealias simd_float3x3 = Matrix3x3<Float>
public typealias simd_float4x4 = Matrix4x4<Float>
public typealias simd_double2x2 = Matrix2x2<Double>
public typealias simd_double3x3 = Matrix3x3<Double>
public typealias simd_double4x4 = Matrix4x4<Double>
public let matrix_identity_float2x2 = simd_float2x2(1), matrix_identity_float3x3 = simd_float3x3(1), matrix_identity_float4x4 = simd_float4x4(1)
public let matrix_identity_double2x2 = simd_double2x2(1), matrix_identity_double3x3 = simd_double3x3(1), matrix_identity_double4x4 = simd_double4x4(1)

@inlinable @inline(__always) public func simd_mul<M: SquareMatrix>(_ a: M, _ b: M) -> M { a * b }
@inlinable @inline(__always) public func simd_mul<M: SquareMatrix>(_ m: M, _ v: M.Column) -> M.Column { m * v }
@inlinable @inline(__always) public func simd_mul<M: SquareMatrix>(_ v: M.Column, _ m: M) -> M.Column { v * m }
@inlinable @inline(__always) public func simd_mul<M: SquareMatrix>(_ s: M.S, _ m: M) -> M { m * s }
@inlinable @inline(__always) public func simd_transpose<M: SquareMatrix>(_ m: M) -> M { m.transpose }
@inlinable @inline(__always) public func simd_inverse<M: SquareMatrix>(_ m: M) -> M { m.inverse }
@inlinable @inline(__always) public func simd_determinant<M: SquareMatrix>(_ m: M) -> M.S { m.determinant }
