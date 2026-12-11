@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import simd
import XCTest
import MetalGraphicsTesting

/// A window's frame commits its GPU work and goes on to the next frame without waiting for it;
/// the next frame waits only before it rewrites the buffers the last one reads (`endFrame`).
/// Frames built that way must come out exactly as frames waited for one by one: damage, glass
/// backdrops and buffers that grow while a frame is in flight included. (Whether a frame waits
/// before writing is not something pixels show reliably: the GPU is usually done by then.)
@MainActor
final class PipelinedFrameTests: XCTestCase {
  /// Text that grows every frame, so the glyph and shape buffers outgrow themselves while a
  /// frame is in flight, a mover, and glass over it, whose backdrop passes reuse their textures.
  private static func scene() -> (tree: UIElement, text: Text, mover: EffectElement) {
    let text = Text("")
    let mover = EffectElement { Rectangle(.red).frame(width: 40, height: 40).cornerRadius(6) }
    let tree = ZStack(alignment: .topLeading) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Pipelined frames")
        text.frame(maxWidth: 300, alignment: .leading)
      }
      mover.position(x: 20, y: 120)
      Rectangle(float4(0, 0, 0, 0)).frame(width: 140, height: 70).glass(in: .rect(cornerRadius: 12)).position(x: 150, y: 150)
    }
    return (tree, text, mover)
  }

  func testPipelinedFramesMatchFramesWaitedFor() {
    let pipelined = Self.scene()
    let p = UIHarness { pipelined.tree }
    p.pipelined = true
    let waited = Self.scene()
    let w = UIHarness { waited.tree }

    for frame in 1 ... 40 {
      let words = String(repeating: "glyph ", count: frame)
      let offset = float2(Float(frame) * 6, Float(frame % 7) * 3)
      pipelined.text.setText(words, p.context)
      pipelined.mover.setOffset(offset, p.context)
      waited.text.setText(words, w.context)
      waited.mover.setOffset(offset, w.context)
      p.step()
      w.step()
      XCTAssertTrue(p.graphics.hasFrameInFlight, "frame \(frame) was waited for")
      XCTAssertFalse(w.graphics.hasFrameInFlight)
      // Reading back waits, so only now and then: the frames between run back to back.
      guard frame % 8 == 0 else { continue }
      guard p.targetPixels() == w.targetPixels() else {
        return XCTFail("pipelined frame \(frame) differs from one waited for")
      }
    }
  }
}
