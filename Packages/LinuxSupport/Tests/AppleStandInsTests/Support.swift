import Foundation

/// The same numbers on every run and system.
struct Random: RandomNumberGenerator {
  var state: UInt64
  init(_ seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
    return z ^ z >> 31
  }
  mutating func below(_ n: Int) -> Int { Int.random(in: 0..<n, using: &self) }
}

/// Text-like, runs, noise, small numbers and repeats from far back.
func sample(_ count: Int, kind: Int, _ random: inout Random) -> [UInt8] {
  var all: [UInt8] = []
  all.reserveCapacity(count + 600)
  let words = ["the ", "smoke ", "rises ", "from ", "a ", "fire", ", and ", "wood", " burns.\n", "0123", "é"].map { Array($0.utf8) }
  while all.count < count {
    switch kind % 5 {
    case 0: all += words[random.below(words.count)]
    case 1: all += repeatElement(UInt8(random.below(4)), count: 1 + random.below(random.below(20) == 0 ? 6000 : 40))
    case 2: all.append(UInt8(truncatingIfNeeded: random.next()))
    case 3: all.append(UInt8(random.below(6) * random.below(6)))
    default:
      if all.count > 8 && random.below(3) > 0 {
        let back = 1 + random.below(min(all.count, random.below(2) == 0 ? 7 : 200_000)), n = 3 + random.below(500), start = all.count - back
        for i in 0..<n { all.append(all[start + i]) }
      } else {
        for _ in 0..<1 + random.below(20) { all.append(UInt8(truncatingIfNeeded: random.next())) }
      }
    }
  }
  all.removeLast(all.count - count)
  return all
}
