import AppKit
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import MetalGraphicsTesting
import simd
import XCTest

/// A `NativeView` in a lazy list's rows (a `ChatTranscript`): the wheel goes past an
/// `.automatic` host to the list, the view is shown and hidden as its row is built and recycled
/// while its host lives on, and it can take its height from its content.
@MainActor
final class NativeViewRowsTests: XCTestCase {
  struct Turn: Identifiable { let id: Int }

  /// The model's hosts, one per turn, made once: what a row is handed each time it is built.
  final class Hosts {
    var made: [Int: NativeViewHost] = [:]
    var built: [Int] = []
    func host(_ id: Int, scrolling: NativeViewHost.Scrolling = .automatic) -> NativeViewHost {
      if let host = self.made[id] { return host }
      let host = NativeViewHost(label: "Widget \(id)", scrolling: scrolling, idealSize: CGSize(width: 200, height: 120)) { NSView() }
      self.made[id] = host
      return host
    }
  }

  func testAnAutomaticHostPassesTheWheelInRowsAndKeepsItElsewhere() throws {
    let hosts = Hosts()
    let alone = NativeViewHost(label: "Alone", idealSize: CGSize(width: 100, height: 60)) { NSView() }
    let pinned = NativeViewHost(label: "Own", scrolling: .view, idealSize: CGSize(width: 100, height: 60)) { NSView() }
    let h = UIHarness(size: float2(400, 500)) {
      VStack(spacing: 0) {
        NativeView(alone).frame(height: 60)
        ChatTranscript(items: (0..<6).map(Turn.init)) { turn in
          NativeView(turn.id == 5 ? pinned : hosts.host(turn.id)).frame(height: 80)
        }
        .frame(height: 400)
      }
    }
    _ = h.settle()
    XCTAssertEqual(NativeViewHost.Scrolling.automatic.passesScroll(inScrollingRows: true), true)
    XCTAssertEqual(try XCTUnwrap(alone.placement).passesScroll, false, "outside rows: the view's")
    XCTAssertEqual(try XCTUnwrap(hosts.made[4]?.placement).passesScroll, true, "in a transcript's rows: the UI's")
    XCTAssertEqual(try XCTUnwrap(pinned.placement).passesScroll, false, "a host that asks for the view's keeps it")
    XCTAssertTrue(h.all(NativeView.self).first { $0.host === hosts.made[4] }?.isInScrollingRows ?? false)
  }

  func testTheViewFollowsItsRowOutAndBackAndItsHostSurvivesRecycling() throws {
    let hosts = Hosts()
    var made = 0
    let transcript = ChatTranscript(items: (0..<200).map(Turn.init)) { turn in
      made += 1
      return NativeView(hosts.host(turn.id)).frame(height: 80)
    }
    transcript.retainedRowLimit = 0
    let h = UIHarness(size: float2(400, 300)) { transcript }
    _ = h.settle()
    let host = try XCTUnwrap(hosts.made[199])
    XCTAssertNotNil(host.placement, "the bottom row is shown")
    let before = made
    transcript.scrollToRow(at: 0, h.context)
    _ = h.settle()
    XCTAssertNil(host.placement, "hidden once its row is recycled")
    transcript.scrollToBottom(h.context)
    _ = h.settle()
    XCTAssertGreaterThan(made, before, "its row was made again")
    XCTAssertTrue(hosts.made[199] === host, "with the same host")
    XCTAssertNotNil(host.placement, "shown again")
    let element = try XCTUnwrap(h.all(NativeView.self).first { $0.host === host })
    XCTAssertTrue(element.mounted)
  }

  func testItTakesItsHeightFromItsContent() throws {
    let host = NativeViewHost(label: "Page", idealSize: CGSize(width: 200, height: 120)) { NSView() }
    let h = UIHarness(size: float2(400, 600)) {
      VStack(spacing: 0) {
        NativeView(host, sizing: .content)
        Spacer()
      }
    }
    let element = try XCTUnwrap(h.first(NativeView.self))
    XCTAssertEqual(element.size, float2(400, 120), "the width offered, the ideal height until the content says")
    host.setContentSize(CGSize(width: 400, height: 340))
    _ = h.settle()
    XCTAssertEqual(element.size.y, 340, "laid out again at the content's height")
    XCTAssertEqual(try XCTUnwrap(host.placement).frame.height, 340)
    let renders = h.renders
    host.setContentSize(CGSize(width: 400, height: 340))
    h.step(frames: 10)
    XCTAssertEqual(h.renders, renders, "an unchanged size changes nothing")
  }

  func testInATranscriptAContentSizedViewGrowsItsRow() throws {
    let hosts = Hosts()
    let transcript = ChatTranscript(items: (0..<5).map(Turn.init)) { turn in
      NativeView(hosts.host(turn.id), sizing: .content)
    }
    let h = UIHarness(size: float2(400, 500)) { transcript }
    _ = h.settle()
    let host = try XCTUnwrap(hosts.made[4])
    host.setContentSize(CGSize(width: 400, height: 260))
    _ = h.settle()
    let element = try XCTUnwrap(h.all(NativeView.self).first { $0.host === host })
    XCTAssertEqual(element.size.y, 260)
    XCTAssertTrue(transcript.isPinnedToBottom)
    XCTAssertEqual(transcript.offset, transcript.scrollableHeight, accuracy: 0.5, "the grown last row is still in view")
  }
}
