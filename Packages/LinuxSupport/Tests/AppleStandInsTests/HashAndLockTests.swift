import AppleStandIns
import Foundation
import Testing
#if canImport(Darwin)
import CryptoKit
import os
#endif

private func hex(_ digest: some Sequence<UInt8>) -> String { digest.map { String(format: "%02x", $0) }.joined() }

@Suite struct Hashes {
  @Test func known() {
    #expect(hex(AppleStandIns.SHA256.hash(data: Data())) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(hex(AppleStandIns.SHA256.hash(data: Data("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let long = Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
    #expect(hex(AppleStandIns.SHA256.hash(data: long)) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    let digest = AppleStandIns.SHA256.hash(data: long)
    #expect(digest == digest.withUnsafeBytes { Data($0) } && digest.hashValue == AppleStandIns.SHA256.hash(data: long).hashValue)
  }

  #if canImport(Darwin)
  @Test func pieces() {
    var random = Random(5)
    for i in 0..<600 {
      let plain = sample(i < 200 ? i : random.below(20_000), kind: 2, &random)
      var ours = AppleStandIns.SHA256(), at = 0
      while at < plain.count {
        let n = min(plain.count - at, random.below(i % 2 == 0 ? 70 : 3000))
        let piece = Array(plain[at..<at + n])
        if i % 3 == 0 { ours.update(data: piece) } else { piece.withUnsafeBytes { ours.update(bufferPointer: $0) } }
        at += n
      }
      let theirs = CryptoKit.SHA256.hash(data: plain)
      #expect(Array(ours.finalize()) == Array(theirs), "case \(i)")
      #expect(Array(AppleStandIns.SHA256.hash(data: Data(plain).dropFirst(plain.isEmpty ? 0 : 1))) == Array(CryptoKit.SHA256.hash(data: plain.dropFirst())))
    }
  }
  #endif
}

@Suite struct Locks {
  @Test func counts() {
    let count = AppleStandIns.OSAllocatedUnfairLock(initialState: 0), empty = AppleStandIns.OSAllocatedUnfairLock()
    DispatchQueue.concurrentPerform(iterations: 10_000) { _ in
      count.withLock { $0 += 1 }
      empty.withLock {}
    }
    #expect(count.withLock { $0 } == 10_000)
    let loose = AppleStandIns.OSAllocatedUnfairLock(uncheckedState: [1])
    #expect(loose.withLockUnchecked { $0.append(2); return $0 } == [1, 2])
  }
}
