import Foundation
import simd

/// How a lamp shares its light among the directions round it: the beam that its maker has measured (an IES file), or one of ours.
/// Only the shape counts: the brightest direction is 1.
public struct LampBeam: Sendable, Equatable {
  /// Ours, by formula.
  public enum Kind: String, Codable, Sendable, CaseIterable { case downlight, pinSpot, flood, wallWasher, street, lowBeam, highBeam, shade }

  /// Why a file cannot be read, in a sentence.
  public struct Failure: Error, Equatable, LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
  }

  /// Nil for a measured one.
  public let kind: Kind?
  public let name: String
  /// Degrees, ascending. There is no light before the first and beyond the last.
  public let away: [Float]
  /// Degrees, ascending, the first from 0 on, the last below 360: it goes round. One angle alone is a beam that is the same all round.
  public let round: [Float]
  /// 0 to 1: for each of `round` one for each of `away`.
  public let light: [Float]
  /// What the brightest direction gave when it was measured, in candela.
  public let candela: Float?

  /// The most angles that a beam has of either sort.
  static let mostAngles = 1440

  private init(kind: Kind?, name: String, away: [Float], round: [Float], light: [Float], candela: Float?) {
    self.kind = kind
    self.name = name
    self.away = away
    self.round = round
    self.light = light
    self.candela = candela
  }

  public init(_ kind: Kind) { self = Self.made(kind).beam }

  /// The beam of an IES file (LM-63).
  /// - Throws: `LampBeam.Failure`
  public init(ies text: String, name: String) throws {
    let measured = try IES.read(text)
    self.init(kind: nil, name: name, away: measured.away, round: measured.round, light: measured.light, candela: measured.candela)
  }

  /// UTF-8, or else Latin-1.
  public init(ies data: Data, name: String) throws {
    guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw Failure(message: "Its text cannot be read.") }
    try self.init(ies: text, name: name)
  }

  // MARK: How bright a direction is

  /// Between the angles in straight lines, for both of them.
  public func strength(away: Float, round: Float) -> Float {
    let tilt = min(max(away, 0), 180)
    guard tilt.isFinite, let first = self.away.first, let last = self.away.last, tilt >= first, tilt <= last else { return 0 }
    let row = Self.index(of: tilt, in: self.away)
    let part = row + 1 < self.away.count ? (tilt - self.away[row]) / (self.away[row + 1] - self.away[row]) : 0
    guard self.round.count > 1 else { return along(0, row, part) }
    guard round.isFinite else { return 0 }
    var turn = round.truncatingRemainder(dividingBy: 360)
    if turn < 0 { turn += 360 }
    if turn >= 360 { turn = 0 }
    // Before the first angle and after the last one it lies between those two.
    let low = turn < self.round[0] ? self.round.count - 1 : Self.index(of: turn, in: self.round)
    let high = (low + 1) % self.round.count
    var span = self.round[high] - self.round[low], past = turn - self.round[low]
    if span <= 0 { span += 360 }
    if past < 0 { past += 360 }
    let from = along(low, row, part)
    return from + (along(high, row, part) - from) * (past / span)
  }

  /// Of a direction in the lamp's own frame, of any length.
  public func strength(_ way: SIMD3<Float>) -> Float {
    if way == .zero { return strength(away: 0, round: 0) }
    // In Double, so that a direction square to the axis is at 90 degrees and not a hair beyond the last angle.
    let exact = SIMD3<Double>(way), degrees = 180 / Double.pi
    return strength(away: Float(atan2(hypot(exact.x, exact.y), exact.z) * degrees), round: Float(atan2(exact.y, exact.x) * degrees))
  }

  /// The largest `away` in which it gives more than a 500th of its brightest light, one step of `away` further out at most.
  public var reach: Float {
    let rows = away.count
    var furthest = 0
    for at in light.indices where light[at] > 0.002 { furthest = max(furthest, at % rows) }
    return away[min(furthest + 1, rows - 1)]
  }

  /// The light `part` of the way from one `away` to the next, at one angle round.
  private func along(_ column: Int, _ row: Int, _ part: Float) -> Float {
    let at = column * away.count + row
    return part > 0 ? light[at] + (light[at + 1] - light[at]) * part : light[at]
  }

  /// The last of the ascending angles that is not above `value`. The first of them is not above it.
  private static func index<Number: Comparable>(of value: Number, in angles: [Number]) -> Int {
    var low = 0, high = angles.count
    while high - low > 1 {
      let middle = (low + high) / 2
      if angles[middle] <= value { low = middle } else { high = middle }
    }
    return low
  }

  // MARK: Ours

  /// One of ours as it was worked out, with the number that its formula was divided by.
  struct Made: Sendable {
    let beam: LampBeam
    let largest: Double
  }

  static func made(_ kind: Kind) -> Made {
    switch kind {
    case .downlight: downlightMade
    case .pinSpot: pinSpotMade
    case .flood: floodMade
    case .wallWasher: wallWasherMade
    case .street: streetMade
    case .lowBeam: lowBeamMade
    case .highBeam: highBeamMade
    case .shade: shadeMade
    }
  }

  private static let downlightMade = make(.downlight)
  private static let pinSpotMade = make(.pinSpot)
  private static let floodMade = make(.flood)
  private static let wallWasherMade = make(.wallWasher)
  private static let streetMade = make(.street)
  private static let lowBeamMade = make(.lowBeam)
  private static let highBeamMade = make(.highBeam)
  private static let shadeMade = make(.shade)

  private static func make(_ kind: Kind) -> Made {
    let (away, round) = grid(kind)
    var values: [Double] = []
    values.reserveCapacity(away.count * round.count)
    for turn in round {
      for tilt in away { values.append(formula(kind, away: Double(tilt), round: Double(turn))) }
    }
    let largest = values.max() ?? 1
    let beam = LampBeam(kind: kind, name: title(kind), away: away, round: round, light: values.map { Float($0 / largest) }, candela: nil)
    return Made(beam: beam, largest: largest)
  }

  private static func title(_ kind: Kind) -> String {
    switch kind {
    case .downlight: "Downlight"
    case .pinSpot: "Pin Spot"
    case .flood: "Flood"
    case .wallWasher: "Wall Washer"
    case .street: "Street Lamp"
    case .lowBeam: "Low Beam"
    case .highBeam: "High Beam"
    case .shade: "Shade"
    }
  }

  /// The angles of one of ours: close together where its light changes quickly.
  private static func grid(_ kind: Kind) -> (away: [Float], round: [Float]) {
    switch kind {
    case .downlight: (angles(0, [(66, 2)]), [0])
    case .pinSpot: (angles(0, [(16, 0.5), (60, 2)]), [0])
    case .flood: (angles(0, [(90, 1)]), turns([(360, 3)]))
    case .wallWasher: (angles(0, [(90, 1)]), turns([(360, 3)]))
    case .street: (angles(0, [(74, 2), (88, 1)]), turns([(360, 3)]))
    case .lowBeam: lowBeamGrid
    case .highBeam: (angles(0, [(14, 0.5), (30, 1), (60, 2)]), turns([(360, 4)]))
    case .shade: (angles(0, [(38, 38), (50, 1), (135, 85), (150, 1.5), (180, 30)]), [0])
    }
  }

  /// The edge of the low beam is half a degree wide, so it needs angles close together where it runs: near the axis, and round near 180 and 0.
  private static var lowBeamGrid: (away: [Float], round: [Float]) {
    let away = angles(0, [(0.25, 0.25), (1.25, 0.03), (2.5, 0.06), (5, 0.12), (8, 0.2), (8.3, 0.015), (9, 0.1), (12, 0.2), (16, 0.25), (20, 0.5), (30, 0.6), (40, 2.5), (60, 5)])
    let round = turns([(165, 7.5), (167, 1.8), (168, 0.45), (172, 0.22), (177, 0.11), (178, 0.22), (183, 0.45), (199, 0.9), (218, 1.8), (240, 3.6), (285, 7.5), (308, 3.6), (328, 1.8),
                       (342, 0.9), (352, 0.45), (359.5, 0.22), (360, 0.45)])
    return (away, round)
  }

  /// From `start` on, in even steps up to the end of each stretch.
  private static func angles(_ start: Double, _ stretches: [(to: Double, step: Double)]) -> [Float] {
    var list = [Float(start)], from = start
    for stretch in stretches {
      let count = max(Int(((stretch.to - from) / stretch.step).rounded(.up)), 1)
      for step in 1...count { list.append(Float(from + (stretch.to - from) * Double(step) / Double(count))) }
      from = stretch.to
    }
    return list
  }

  /// Angles round the lamp, without the 360 that is 0 again.
  private static func turns(_ stretches: [(to: Double, step: Double)]) -> [Float] { Array(angles(0, stretches).dropLast()) }

  // MARK: Formulas

  /// The light of one of ours, before it is divided by its largest value. Degrees.
  static func formula(_ kind: Kind, away t: Double, round p: Double) -> Double {
    switch kind {
    case .downlight: half(pow(t / 30, 2.4)) * (1 - step(50, 65, t))
    case .pinSpot: (half(square(t / 5)) + 0.03 * half(square(t / 18))) * (1 - step(45, 60, t))
    case .flood: onPlane(t, p) { h, v in half(pow(abs(h) / 50, 4) + pow(abs(v) / 35, 4)) } * (1 - step(75, 89, t))
    case .wallWasher: onPlane(t, p, wallWash) * (1 - step(75, 89, t))
    case .street: street(t, p)
    case .lowBeam: onPlane(t, p, lowBeam) * (1 - step(50, 60, t))
    case .highBeam: onPlane(t, p, highBeam) * (1 - step(50, 60, t))
    case .shade: 0.08 + 0.92 * (1 - step(38, 50, t)) + 0.55 * step(135, 150, t)
    }
  }

  private static func half(_ x: Double) -> Double { exp(-log(2) * x) }
  private static func square(_ x: Double) -> Double { x * x }
  private static func step(_ from: Double, _ to: Double, _ x: Double) -> Double {
    let part = min(max((x - from) / (to - from), 0), 1)
    return part * part * (3 - 2 * part)
  }

  /// `light` of the degrees to the right and up of a direction, only in front of the lamp.
  private static func onPlane(_ t: Double, _ p: Double, _ light: (_ h: Double, _ v: Double) -> Double) -> Double {
    let way = direction(t, p)
    guard way.z > 0 else { return 0 }
    return light(atan2(-way.x, way.z) * 180 / .pi, atan2(way.y, way.z) * 180 / .pi)
  }

  private static func direction(_ t: Double, _ p: Double) -> SIMD3<Double> {
    let tilt = t * .pi / 180, turn = p * .pi / 180
    return SIMD3(sin(tilt) * cos(turn), sin(tilt) * sin(turn), cos(tilt))
  }

  private static func wallWash(_ h: Double, _ v: Double) -> Double {
    let d = v - 40
    return half(square(d / (d > 0 ? 18 : 30)) + square(h / 45))
  }

  private static func street(_ t: Double, _ p: Double) -> Double {
    let way = direction(t, p)
    func lobe(_ turn: Double) -> Double {
      let middle = direction(62, turn)
      let between = atan2(simd_length(simd_cross(way, middle)), simd_dot(way, middle)) * 180 / .pi
      return half(square(between / 20))
    }
    let under = t < 90 ? 0.3 * cos(t * .pi / 180) : 0
    return (max(lobe(18), lobe(162)) + under) * (1 - step(76, 88, t))
  }

  private static func lowBeam(_ h: Double, _ v: Double) -> Double {
    let edge = -0.57 + min(max(h, 0), 8) * tan(15 * .pi / 180)
    let below = half(square((h - 1) / 14)) * half(pow(max(edge - v, 0) / 3, 1.2))
    let above = 0.006 * half(square(h / 20) + square(v / 8))
    let s = step(edge - 0.25, edge + 0.25, v)
    return below * (1 - s) + above * s
  }

  private static func highBeam(_ h: Double, _ v: Double) -> Double {
    half(square(h / 6) + square(v / 3.5)) + 0.15 * half(square(h / 20) + square(v / 7))
  }
}

// MARK: - Codable

/// Ours as their kind only, a measured one with all of its angles.
extension LampBeam: Codable {
  private enum Key: String, CodingKey { case kind, name, away, round, light, candela }

  public init(from decoder: any Decoder) throws {
    let box = try decoder.container(keyedBy: Key.self)
    func broken(_ sentence: String) -> DecodingError { .dataCorrupted(.init(codingPath: box.codingPath, debugDescription: sentence)) }
    if box.contains(.kind) {
      let word = try box.decode(String.self, forKey: .kind)
      guard let kind = Kind(rawValue: word) else { throw broken("The kind of beam “\(word)” is not known.") }
      self.init(kind)
      return
    }
    let name = try box.decode(String.self, forKey: .name)
    let away = try box.decode([Float].self, forKey: .away)
    let round = try box.decode([Float].self, forKey: .round)
    let light = try box.decode([Float].self, forKey: .light)
    let candela = try box.decodeIfPresent(Float.self, forKey: .candela)
    if let flaw = Self.flaw(away: away, round: round, light: light) { throw broken(flaw) }
    if let candela, !(candela.isFinite && candela > 0) { throw broken("Its candela are not a number above 0.") }
    self.init(kind: nil, name: name, away: away, round: round, light: light, candela: candela)
  }

  public func encode(to encoder: any Encoder) throws {
    var box = encoder.container(keyedBy: Key.self)
    if let kind {
      try box.encode(kind, forKey: .kind)
      return
    }
    try box.encode(name, forKey: .name)
    try box.encode(away, forKey: .away)
    try box.encode(round, forKey: .round)
    try box.encode(light, forKey: .light)
    try box.encodeIfPresent(candela, forKey: .candela)
  }

  /// What is wrong with the angles and the light of a measured beam, if anything is.
  private static func flaw(away: [Float], round: [Float], light: [Float]) -> String? {
    guard (2...mostAngles).contains(away.count) else { return "It needs 2 to \(mostAngles) angles away from the axis, and has \(away.count)." }
    guard (1...mostAngles).contains(round.count) else { return "It needs 1 to \(mostAngles) angles round the axis, and has \(round.count)." }
    guard away.allSatisfy({ $0 >= 0 && $0 <= 180 }) else { return "Its angles away from the axis do not lie between 0 and 180 degrees." }
    guard round.allSatisfy({ $0 >= 0 && $0 < 360 }) else { return "Its angles round the axis do not lie from 0 to below 360 degrees." }
    guard ascends(away) else { return "Its angles away from the axis do not ascend." }
    guard ascends(round) else { return "Its angles round the axis do not ascend." }
    guard light.count == away.count * round.count else { return "It has \(light.count) values of light for \(away.count * round.count) directions." }
    guard light.allSatisfy({ $0 >= 0 && $0 <= 1 }) else { return "Its values of light do not lie between 0 and 1." }
    guard light.contains(where: { $0 > 0 }) else { return "It gives no light." }
    return nil
  }

  fileprivate static func ascends(_ angles: [Float]) -> Bool { zip(angles, angles.dropFirst()).allSatisfy { $0 < $1 } }
}

// MARK: - IES files

/// Reads an IES file of LM-63.
private enum IES {
  struct Measured {
    let away: [Float], round: [Float], light: [Float]
    let candela: Float
  }

  /// The numbers of a file as they stand, one after another.
  struct Numbers {
    var words: ArraySlice<Substring>

    mutating func take(_ count: Int, _ what: String) throws -> [Double] {
      guard words.count >= count else { throw fail("Its numbers end too early: \(words.count) of \(count) \(what) are there.") }
      let taken = try words.prefix(count).map { word in
        guard let number = Double(word), number.isFinite else { throw fail("“\(word)” stands where a number should be.") }
        return number
      }
      words = words.dropFirst(count)
      return taken
    }
  }

  /// What stands before the angles.
  struct Head {
    let factor: Double
    let vertical: Int, horizontal: Int, type: Int
  }

  static func fail(_ message: String) -> LampBeam.Failure { LampBeam.Failure(message: message) }

  static func read(_ text: String) throws -> Measured {
    var numbers = try afterTilt(text)
    let head = try head(&numbers)
    let vertical = try angles(&numbers, head.vertical, "vertical")
    let horizontal = try angles(&numbers, head.horizontal, "horizontal")
    let candela = try numbers.take(head.vertical * head.horizontal, "values").map { max($0 * head.factor, 0) }
    return head.type == 1 ? try typeC(vertical, horizontal, candela) : try typeAB(vertical, horizontal, candela, type: head.type)
  }

  /// The numbers after the TILT line, without its table.
  static func afterTilt(_ text: String) throws -> Numbers {
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    for (at, line) in lines.enumerated() {
      let bare = line.drop { $0.isWhitespace || $0 == "\u{FEFF}" }
      guard bare.prefix(5).uppercased() == "TILT=" else { continue }
      let words = lines[(at + 1)...].flatMap { $0.split { $0.isWhitespace || $0 == "," } }
      var numbers = Numbers(words: words[...])
      if bare.dropFirst(5).trimmingCharacters(in: .whitespaces).uppercased() == "INCLUDE" { try skipTilt(&numbers) }
      return numbers
    }
    throw fail("It has no TILT line, so it is no IES file.")
  }

  static func skipTilt(_ numbers: inout Numbers) throws {
    let start = try numbers.take(2, "numbers of its tilt table")
    guard let count = Int(exactly: start[1]), (0...100_000).contains(count) else { throw fail("Its tilt table cannot have \(plain(start[1])) angles.") }
    _ = try numbers.take(2 * count, "numbers of its tilt table")
  }

  static func head(_ numbers: inout Numbers) throws -> Head {
    let n = try numbers.take(13, "numbers before its angles")
    func factor(_ value: Double) -> Double { value > 0 ? value : 1 }
    let vertical = try count(n[3], 2, "vertical"), horizontal = try count(n[4], 1, "horizontal")
    guard let type = Int(exactly: n[5]), (1...3).contains(type) else { throw fail("The photometric type \(plain(n[5])) is not known.") }
    return Head(factor: factor(n[2]) * factor(n[10]) * factor(n[11]), vertical: vertical, horizontal: horizontal, type: type)
  }

  static func count(_ value: Double, _ least: Int, _ sort: String) throws -> Int {
    let most = LampBeam.mostAngles
    guard let count = Int(exactly: value), count >= least, count <= most else {
      throw fail("It says that it has \(plain(value)) \(sort) angles, and it can have \(least) to \(most).")
    }
    return count
  }

  /// A number as a person writes it.
  static func plain(_ value: Double) -> String { Int(exactly: value).map { "\($0)" } ?? "\(value)" }

  static func angles(_ numbers: inout Numbers, _ count: Int, _ sort: String) throws -> [Float] {
    let angles = try numbers.take(count, "\(sort) angles").map { Float($0) }
    guard LampBeam.ascends(angles) else { throw fail("Its \(sort) angles do not ascend.") }
    return angles
  }

  /// Divides the values by the largest of them.
  static func measured(away: [Float], round: [Float], values: [Double]) throws -> Measured {
    let largest = values.max() ?? 0
    guard largest > 0 else { throw fail("It gives no light.") }
    let candela = Float(largest)
    guard candela.isFinite, candela > 0 else { throw fail("Its values are too large or too small to be candela.") }
    return Measured(away: away, round: round, light: values.map { Float($0 / largest) }, candela: candela)
  }

  // MARK: Type C

  static func typeC(_ vertical: [Float], _ horizontal: [Float], _ candela: [Double]) throws -> Measured {
    guard vertical.allSatisfy({ $0 >= 0 && $0 <= 180 }) else { throw fail("Its vertical angles do not lie between 0 and 180 degrees.") }
    let fan = try fan(horizontal)
    guard fan.count <= LampBeam.mostAngles else { throw fail("Its horizontal angles make more than \(LampBeam.mostAngles) round the lamp.") }
    let values = fan.flatMap { candela[($0.column * vertical.count)..<(($0.column + 1) * vertical.count)] }
    return try measured(away: vertical, round: fan.map(\.angle), values: values)
  }

  /// Every angle round the lamp, with the column of the file that holds its light: what is left out is a mirror of what is there.
  static func fan(_ horizontal: [Float]) throws -> [(angle: Float, column: Int)] {
    guard horizontal.count > 1, let first = horizontal.first, let last = horizontal.last else { return [(0, 0)] }
    let whole = first == 0 && last == 360
    guard first >= 0, last < 360 || whole else { throw fail("Its horizontal angles do not lie between 0 and 360 degrees.") }
    let mirrors: (Float) -> [Float] = switch (first, last) {
    case (0, 90): { [$0, 180 - $0, 180 + $0, 360 - $0] }
    case (0, 180): { [$0, 360 - $0] }
    case (90, 270): { [$0, 180 - $0] }
    default: { [$0] }
    }
    let all = horizontal.enumerated().flatMap { column, angle in mirrors(angle).map { (angle: wrapped($0), column: column) } }
    var fan: [(angle: Float, column: Int)] = []
    for next in all.sorted(by: { ($0.angle, $0.column) < ($1.angle, $1.column) }) {
      if let before = fan.last, next.angle - before.angle < 0.001 { continue }
      fan.append(next)
    }
    return fan
  }

  /// From 0 to below 360.
  static func wrapped(_ angle: Float) -> Float {
    let turn = angle < 0 ? angle + 360 : angle
    return turn > 359.999 ? 0 : turn
  }

  // MARK: Types A and B

  /// The light of a file of type A or B at its angles V and H.
  struct Table {
    let vertical: [Double], horizontal: [Double], candela: [Double]

    /// Between the four values around it, 0 outside the measured angles.
    func value(v: Double, h: Double) -> Double {
      guard let row = place(v, in: vertical), let column = place(h, in: horizontal) else { return 0 }
      func along(_ at: Int) -> Double {
        let low = candela[at * vertical.count + row.low], high = candela[at * vertical.count + row.high]
        return low + (high - low) * row.part
      }
      let low = along(column.low)
      return low + (along(column.high) - low) * column.part
    }

    /// Angles that begin at 0 or later stand for both sides.
    private func place(_ angle: Double, in angles: [Double]) -> (low: Int, high: Int, part: Double)? {
      guard let first = angles.first, let last = angles.last else { return nil }
      let asked = first >= 0 ? abs(angle) : angle, slack = 1e-6
      guard asked >= first - slack, asked <= last + slack else { return nil }
      let within = min(max(asked, first), last)
      let low = angles.lastIndex { $0 <= within } ?? 0, high = min(low + 1, angles.count - 1)
      return (low, high, high > low ? (within - angles[low]) / (angles[high] - angles[low]) : 0)
    }
  }

  static func typeAB(_ vertical: [Float], _ horizontal: [Float], _ candela: [Double], type: Int) throws -> Measured {
    guard (vertical + horizontal).allSatisfy({ abs($0) <= 180 }) else { throw fail("Its angles do not lie between -180 and 180 degrees.") }
    let table = Table(vertical: vertical.map(Double.init), horizontal: horizontal.map(Double.init), candela: candela)
    let fine = [table.vertical, table.horizontal].contains { angles in zip(angles, angles.dropFirst()).contains { $1 - $0 < 0.999 } }
    let step: Float = fine ? 0.5 : 1
    let away = (0...Int(90 / step)).map { Float($0) * step }, round = (0..<72).map { Float($0) * 5 }
    var values: [Double] = []
    values.reserveCapacity(away.count * round.count)
    for turn in round {
      for tilt in away { values.append(seen(table, type: type, away: Double(tilt), round: Double(turn))) }
    }
    return try measured(away: away, round: round, values: values)
  }

  /// What the table gives in one of our directions.
  static func seen(_ table: Table, type: Int, away: Double, round: Double) -> Double {
    let tilt = away * .pi / 180, turn = round * .pi / 180, degrees = 180 / Double.pi
    // Our x is to the left, so to the right is -x.
    let r = -sin(tilt) * cos(turn), u = sin(tilt) * sin(turn), a = cos(tilt)
    if type == 3 { return table.value(v: asin(min(max(u, -1), 1)) * degrees, h: atan2(r, a) * degrees) }
    return table.value(v: atan2(u, a) * degrees, h: asin(min(max(r, -1), 1)) * degrees)
  }
}

// MARK: - Colour

/// The colour of a lamp's light.
public enum LampColor {
  /// The colour of a lamp of so many kelvin, as linear light of Rec. 709 with a brightness of 1 (0.2126 R + 0.7152 G + 0.0722 B), nothing below 0.
  public static func light(kelvin: Float) -> SIMD3<Float> {
    let at = chromaticity(kelvin: Double(kelvin))
    let xyz = SIMD3<Double>(at.x / at.y, 1, (1 - at.x - at.y) / at.y)
    let rows = [SIMD3(3.2409699, -1.5373832, -0.4986108), SIMD3(-0.9692436, 1.8759675, 0.0415551), SIMD3(0.0556301, -0.2039770, 1.0569715)]
    let rgb = simd_max(SIMD3(simd_dot(rows[0], xyz), simd_dot(rows[1], xyz), simd_dot(rows[2], xyz)), SIMD3<Double>(repeating: 0))
    return SIMD3<Float>(rgb / simd_dot(rgb, SIMD3(0.2126, 0.7152, 0.0722)))
  }

  /// x and y of 1931: a glowing body below 4000 K, daylight from 5000 K on, and between them a mix of the two.
  static func chromaticity(kelvin: Double) -> SIMD2<Double> {
    let t = min(max(kelvin, 1000), 25000), day = min(max(t - 4000, 0) / 1000, 1)
    // Krystek (1985), for u and v of 1960.
    let u = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * t * t) / (1 + 8.42420235e-4 * t + 7.08145163e-7 * t * t)
    let v = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * t * t) / (1 - 2.89741816e-5 * t + 1.61456053e-7 * t * t)
    var at = SIMD2(3 * u, 2 * v) / (2 * u - 8 * v + 4)  // x and y of 1931
    if day > 0 {  // CIE 15, daylight
      let s = 1000 / max(t, 4000), x = t <= 7000 ? ((-4.6070 * s + 2.9678) * s + 0.09911) * s + 0.244063 : ((-2.0064 * s + 1.9018) * s + 0.24748) * s + 0.237040
      at += (SIMD2(x, (-3 * x + 2.870) * x - 0.275) - at) * day
    }
    return at
  }
}
