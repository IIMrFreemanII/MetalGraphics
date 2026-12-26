import Foundation
import MetalGraphicsAutomation
import XCTest

/// The connection between an app and what drives it.
final class AutomationSocketTests: XCTestCase {
  func testALongAnswerArrivesAtOnce() throws {
    // As long as the picture of a large window. Looked through from the start after each piece, it took 7 s.
    let picture = String(repeating: "x", count: 4_000_000)
    let path = "/tmp/mg-\(UUID().uuidString.prefix(8)).sock"
    let server = try AutomationSocketServer(socketPath: path) { $0["long"].bool == true ? ["image": .string(picture)] : ["image": "short"] }
    defer { server.stop() }
    let connection = try AutomationConnection(path: path)
    let start = ContinuousClock.now
    XCTAssertEqual(try connection.call(["long": true])["image"].string?.utf8.count, picture.utf8.count)
    let took = ContinuousClock.now - start
    print("MEASURED 4 MB in \(took)")
    XCTAssertLessThan(took, .seconds(2))
    XCTAssertEqual(try connection.call(["long": false])["image"].string, "short", "the next one begins where it ended")
  }
}
