import AppKit
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import MetalGraphicsTesting
import simd
import XCTest

/// A playback a test drives: no sound, a clock it sets.
final class FakePlayback: MediaPlayback {
  var duration: Double = 10
  var currentTime: Double = 0
  var isPlaying = false
  var volume: Float = 1
  func play() { self.isPlaying = true }
  func pause() { self.isPlaying = false }
}

/// `ImageViewer`, `MaskPainter` and `MediaPlayer` through `UIHarness`: their geometry, their
/// pointer and keys, and what they report.
@MainActor
final class MediaViewTests: XCTestCase {
  /// A 200 by 100 pixel image: red on the left half, blue on the right.
  static let texture: BitmapTexture = {
    let context = CGContext(
      data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    context.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
    return ImageManager.shared.texture(for: context.makeImage()!)!
  }()

  // MARK: ImageViewer

  /// In 400 by 300 with 24 round it, the image is fitted at 1.76 points a pixel: 352 by 176, from (24, 62).
  private func viewer(mode: ImageViewerMode = .single) -> (UIHarness, ImageViewer, () -> [ImageViewerZoom]) {
    let viewer = ImageViewer("Viewer", image: Self.texture, compare: Self.texture, mode: mode)
    var zooms: [ImageViewerZoom] = []
    viewer.onZoomChange = { zooms.append($0) }
    let h = UIHarness(size: SIMD2(400, 300)) { viewer.frame(width: 400, height: 300) }
    return (h, viewer, { zooms })
  }

  func testTheZoomStepsThroughActualSizeAndPansWithinItsLimits() {
    let fit: Float = 1.76
    let z = ImageViewerZoom(zoom: 0.5)
    XCTAssertEqual(z.stepped(1, fit: fit).zoom, 1 / fit, accuracy: 0.0001, "lands on actual size as it passes it")
    XCTAssertEqual(ImageViewerZoom.fitted.stepped(1, fit: fit).zoom, 1.25)
    let zoomed = ImageViewerZoom.fitted.zoomed(to: 2, anchor: SIMD2(100, 0), fit: fit)
    XCTAssertEqual(zoomed.offset, SIMD2(-100, 0), "the point under the anchor stays")
    XCTAssertEqual(zoomed.zoomed(to: 0.8, fit: fit).offset, .zero, "fitted or smaller: centred again")
    XCTAssertEqual(ImageViewerZoom.fitted.zoomed(to: 100, fit: fit).zoom, 16 / fit)
    let panned = ImageViewerZoom.fitted.panned(by: SIMD2(1000, 0), box: SIMD2(400, 300), fitted: SIMD2(352, 176))
    XCTAssertEqual(panned.offset.x, 316, "60 points stay in view")
    XCTAssertEqual(ImageViewerZoom(zoom: 2).percent(fit: fit), 352)
  }

  func testTheImageIsFittedInTheMiddle() {
    let (_, viewer, _) = self.viewer()
    XCTAssertEqual(viewer.fit, 1.76, accuracy: 0.0001)
    XCTAssertEqual(viewer.imageFrame.origin.x, 24, accuracy: 0.01)
    XCTAssertEqual(viewer.imageFrame.origin.y, 62, accuracy: 0.01)
    XCTAssertEqual(viewer.imageFrame.size.x, 352, accuracy: 0.01)
  }

  func testDraggingPansDoubleClickingZoomsAndKeysFitAndShowActualSize() {
    let (h, viewer, zooms) = self.viewer()
    h.drag(from: SIMD2(200, 150), to: SIMD2(250, 170))
    XCTAssertEqual(viewer.zoom.offset, SIMD2(50, 20))
    XCTAssertEqual(zooms().last?.offset, SIMD2(50, 20), "written to the binding")
    h.press("f")
    XCTAssertTrue(viewer.zoom.isFitted)
    h.doubleClick(at: SIMD2(200, 150))
    XCTAssertEqual(viewer.zoom.zoom, 2, "twice the fitted size: the image is shown under actual size fitted")
    h.doubleClick(at: SIMD2(200, 150))
    XCTAssertTrue(viewer.zoom.isFitted, "and back")
    h.press("0")
    XCTAssertEqual(viewer.zoom.percent(fit: viewer.fit), 100)
    h.press("=")
    XCTAssertEqual(viewer.zoom.percent(fit: viewer.fit), 125)
  }

  func testScrollPansAndCommandScrollZoomsRoundThePointer() {
    let (h, viewer, _) = self.viewer()
    h.scroll(by: SIMD2(10, 5), at: SIMD2(200, 150))
    XCTAssertEqual(viewer.zoom.offset, SIMD2(10, 5))
    h.input.commandPressed = true
    h.scroll(by: SIMD2(0, 50), at: SIMD2(200, 150))
    h.input.commandPressed = false
    XCTAssertGreaterThan(viewer.zoom.zoom, 1.5)
  }

  func testAClickBesideTheImageIsABackgroundTap() {
    let (h, viewer, _) = self.viewer()
    var taps = 0
    viewer.onBackgroundTap = { taps += 1 }
    h.click(at: SIMD2(200, 150))
    XCTAssertEqual(taps, 0)
    h.click(at: SIMD2(200, 20))
    XCTAssertEqual(taps, 1)
  }

  func testInSplitModeAPressOnTheImageMovesTheDivider() {
    let (h, viewer, zooms) = self.viewer(mode: .split)
    var splits: [Float] = []
    viewer.onSplitChange = { splits.append($0) }
    h.drag(from: SIMD2(24 + 352 * 0.25, 150), to: SIMD2(24 + 352 * 0.8, 150))
    XCTAssertEqual(viewer.split, 0.8, accuracy: 0.001)
    XCTAssertEqual(splits.first ?? 0, 0.25, accuracy: 0.001, "the press moved it")
    XCTAssertTrue(zooms().isEmpty, "no pan")
    let divider = try! XCTUnwrap(viewer.automationItems().first { $0.type == "ImageViewerDivider" })
    XCTAssertEqual(divider.label, "Viewer divider")
    XCTAssertEqual(divider.center.x, 24 + 352 * 0.8, accuracy: 0.01)
  }

  func testTheSplitDrawsBOnTheRightOfTheDivider() {
    let red = ImageViewer("Split", image: Self.texture, compare: Self.mirrored, mode: .split, split: 0.5)
    let h = UIHarness(size: SIMD2(400, 300)) { red.frame(width: 400, height: 300) }
    // Left quarter: A's red; right quarter: B's, which is red there too (mirrored) instead of A's blue.
    let left = h.pixel(at: SIMD2(24 + 352 * 0.25, 150))
    let right = h.pixel(at: SIMD2(24 + 352 * 0.75, 150))
    XCTAssertGreaterThan(left.x, left.z)
    XCTAssertGreaterThan(right.x, right.z, "B on the right")
  }

  /// Blue on the left, red on the right.
  static let mirrored: BitmapTexture = {
    let context = CGContext(
      data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
    return ImageManager.shared.texture(for: context.makeImage()!)!
  }()

  func testTheDifferenceOfAnImageAndItselfIsBlack() throws {
    let context = CGContext(
      data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(red: 0.5, green: 0.2, blue: 0.9, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    let image = try XCTUnwrap(context.makeImage())
    let difference = try XCTUnwrap(ImageDifference.make(image, image))
    XCTAssertEqual(difference.width, 8)
    let bytes = try XCTUnwrap(difference.dataProvider?.data as Data?)
    XCTAssertLessThan(Int(bytes[0]) + Int(bytes[1]) + Int(bytes[2]), 6)
  }

  // MARK: MaskPainter

  /// In 400 by 300 with 12 round it, the image is 376 by 188 from (12, 56).
  private func painter(strokes: [MaskStroke] = []) -> (UIHarness, MaskPainter, () -> [MaskStroke]) {
    let painter = MaskPainter("Painter", image: Self.texture, strokes: strokes, brush: 0.1)
    var reported: [MaskStroke] = []
    painter.onStroke = { reported.append($0) }
    let h = UIHarness(size: SIMD2(400, 300)) { painter.frame(width: 400, height: 300) }
    return (h, painter, { reported })
  }

  func testADragPaintsOneStrokeReportedOnRelease() {
    let (h, painter, reported) = self.painter()
    XCTAssertEqual(painter.coverage, 0)
    h.mouseDown(at: SIMD2(12 + 94, 56 + 94))
    h.mouseDrag(to: SIMD2(12 + 188, 56 + 94))
    h.mouseDrag(to: SIMD2(12 + 282, 56 + 94))
    XCTAssertTrue(reported().isEmpty, "not until the release")
    XCTAssertGreaterThan(painter.coverage, 0.03, "drawn while it moves")
    h.mouseUp(at: SIMD2(12 + 282, 56 + 94))
    let stroke = try! XCTUnwrap(reported().first)
    XCTAssertEqual(reported().count, 1)
    XCTAssertEqual(stroke.points.first!.x, 0.25, accuracy: 0.001)
    XCTAssertEqual(stroke.points.last!.x, 0.75, accuracy: 0.001)
    XCTAssertEqual(stroke.points.first!.y, 0.5, accuracy: 0.001)
    XCTAssertEqual(stroke.width, 0.1)
    XCTAssertFalse(stroke.erase)
    let painted = painter.coverage
    painter.setStrokes([stroke], h.context)
    XCTAssertEqual(painter.coverage, painted, "passed back, it is not drawn again")
    painter.setStrokes([], h.context)
    XCTAssertEqual(painter.coverage, 0, "an undo draws the mask again")
  }

  func testTheEraserPaintsTheMaskAway() {
    let line = MaskStroke(points: [SIMD2(0.2, 0.5), SIMD2(0.8, 0.5)], width: 0.1)
    let (h, painter, _) = self.painter(strokes: [line])
    XCTAssertGreaterThan(painter.coverage, 0.05)
    var eraser = line
    eraser.width = 0.3
    eraser.erase = true
    painter.setStrokes([line, eraser], h.context)
    XCTAssertEqual(painter.coverage, 0, accuracy: 0.001)
  }

  func testAPressBesideTheImagePaintsNothing() {
    let (h, _, reported) = self.painter()
    h.drag(from: SIMD2(4, 4), to: SIMD2(100, 20))
    XCTAssertTrue(reported().isEmpty)
  }

  func testTheMaskIsShownOverTheImageInTheDestructiveHue() {
    let line = MaskStroke(points: [SIMD2(0.6, 0.2), SIMD2(0.9, 0.8)], width: 0.2)
    let (h, _, _) = self.painter(strokes: [line])
    // Over the blue half: the mask's red mixed in.
    let p = h.pixel(at: SIMD2(12 + 376 * 0.75, 56 + 188 * 0.5))
    XCTAssertGreaterThan(p.x, 80)
  }

  func testTheRasterIsWhiteWhereThePaintIsAndBlackElsewhere() throws {
    let line = MaskStroke(points: [SIMD2(0.1, 0.5), SIMD2(0.9, 0.5)], width: 0.1)
    let image = try XCTUnwrap(MaskRaster.render(strokes: [line], width: 200, height: 100))
    XCTAssertEqual(image.width, 200)
    XCTAssertEqual(image.height, 100)
    let bytes = try XCTUnwrap(image.dataProvider?.data as Data?)
    let row = image.bytesPerRow
    XCTAssertEqual(bytes[50 * row + 100], 255, "the middle")
    XCTAssertEqual(bytes[5 * row + 100], 0, "the top")
    XCTAssertNotNil(MaskRaster.png(image))
  }

  func testPaintingThroughTheActionReportsTheStroke() {
    let (_, painter, reported) = self.painter()
    painter.paint(MaskStroke(points: [SIMD2(0.5, 0.5)], width: 0.2))
    XCTAssertEqual(reported().count, 1)
    XCTAssertGreaterThan(painter.coverage, 0.01, "a dot")
    XCTAssertEqual(painter.automationItems().first?.label, "Painter canvas")
  }

  // MARK: MediaPlayer

  private func player(size: SIMD2<Float> = SIMD2(480, 280)) -> (UIHarness, MediaPlayer, FakePlayback) {
    let playback = FakePlayback()
    let player = MediaPlayer("Tone", playback: playback, kind: .audio, name: "tone.wav",
                             peaks: (0 ..< 40).map { Float($0 % 5) / 4 })
    let h = UIHarness(size: size) { player.frame(width: size.x, height: size.y) }
    return (h, player, playback)
  }

  private func item(_ h: UIHarness, _ type: String) -> AutomationItem? {
    h.all(MediaAudioView.self).first?.automationItems().first { $0.type == type }
  }

  func testThePlayButtonPlaysAndPausesAndTheWaveformSeeks() throws {
    let (h, player, playback) = self.player()
    var states: [Bool] = []
    player.onStateChange = { states.append($0.isPlaying) }
    let button = try XCTUnwrap(self.item(h, "MediaPlayButton"))
    XCTAssertEqual(button.label, "Play")
    h.click(at: button.center)
    XCTAssertTrue(playback.isPlaying)
    XCTAssertEqual(self.item(h, "MediaPlayButton")?.label, "Pause")
    h.click(at: button.center)
    XCTAssertFalse(playback.isPlaying)
    XCTAssertEqual(states, [true, false])

    let wave = try XCTUnwrap(self.item(h, "Waveform"))
    h.click(at: SIMD2(wave.bounds.x + wave.bounds.z * 0.25, wave.center.y))
    XCTAssertEqual(playback.currentTime, 2.5, accuracy: 0.01)
    h.press(" ")
    XCTAssertTrue(playback.isPlaying, "Space, once it has focus")
  }

  func testItDrawsEachFrameWhilePlayingAndIsIdlePaused() {
    let (h, player, playback) = self.player()
    h.step(frames: 3)
    var renders = h.renders
    h.step(frames: 3)
    XCTAssertEqual(h.renders, renders, "idle")
    player.play()
    h.step()
    renders = h.renders
    for _ in 0 ..< 3 {
      playback.currentTime += 0.1
      h.step()
    }
    XCTAssertEqual(h.renders, renders + 3, "a frame each")
    player.pause()
    h.step(frames: 2)
    renders = h.renders
    h.step(frames: 3)
    XCTAssertEqual(h.renders, renders, "idle again")
  }

  func testPlayingAtTheEndStartsAgainAndSeeksStayInside() {
    let (_, player, playback) = self.player()
    playback.currentTime = 10
    player.play()
    XCTAssertEqual(playback.currentTime, 0)
    player.seek(to: 99)
    XCTAssertEqual(playback.currentTime, 10)
    player.seek(fraction: 0.5)
    XCTAssertEqual(playback.currentTime, 5)
  }

  func testUnder96PointsHighItIsOneRow() throws {
    let (h, _, _) = self.player(size: SIMD2(320, 40))
    let button = try XCTUnwrap(self.item(h, "MediaPlayButton"))
    XCTAssertEqual(button.bounds.x, 10, accuracy: 0.01)
    XCTAssertEqual(button.bounds.z, 28, accuracy: 0.01)
    XCTAssertEqual(MediaAudioView.format(65.25, tenths: true), "1:05.2")
    XCTAssertEqual(MediaAudioView.format(5, tenths: false), "0:05")
  }

  /// Another file while mounted: the old file's view leaves the window (no stale frame observer or native view), the
  /// new one is mounted, and a frame afterwards reaches only it.
  func testAnotherFileReplacesTheOldViewInTheWindow() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("media-seturl-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let player = MediaPlayer("Result", url: dir.appendingPathComponent("a.wav"), kind: .audio)
    let h = UIHarness(size: SIMD2(480, 280)) { player.frame(width: 480, height: 280) }
    h.settle()
    let first = try XCTUnwrap(h.all(MediaAudioView.self).first)
    XCTAssertTrue(first.mounted)
    player.setURL(dir.appendingPathComponent("b.wav"), h.context)
    h.settle()
    XCTAssertFalse(first.mounted, "the old file's view is unmounted")
    let second = try XCTUnwrap(h.all(MediaAudioView.self).first { $0.mounted })
    XCTAssertFalse(second === first)
    player.setURL(dir.appendingPathComponent("c.mov"), h.context)
    h.settle()
    XCTAssertFalse(second.mounted)
    let native = try XCTUnwrap(h.all(NativeView.self).first)
    XCTAssertTrue(native.mounted, "a video is a native view, mounted")
    player.setURL(dir.appendingPathComponent("d.wav"), h.context)
    h.settle()
    XCTAssertFalse(native.mounted, "and goes when the next file is a sound")
    h.step(frames: 3)
  }

  func testAMutedPlayerPlaysSilently() {
    let playback = FakePlayback()
    _ = MediaPlayer("Quiet", playback: playback, kind: .audio, muted: true)
    XCTAssertEqual(playback.volume, 0)
    XCTAssertEqual(MediaKind(url: URL(fileURLWithPath: "/a.mov")), .video)
    XCTAssertEqual(MediaKind(url: URL(fileURLWithPath: "/a.wav")), .audio)
  }

  func testAVideoIsANativeViewForAVKitsPlayer() {
    let player = MediaPlayer("Clip", url: URL(fileURLWithPath: "/nonexistent.mov"))
    XCTAssertEqual(player.kind, .video)
    let h = UIHarness(size: SIMD2(480, 270)) { player.frame(width: 480, height: 270) }
    let native = try! XCTUnwrap(h.all(NativeView.self).first)
    XCTAssertEqual(native.host.label, "Clip")
    XCTAssertNotNil(native.host.placement, "placed by the frame")
  }

  func testTheWaveformReportsWhereItIsPressed() {
    var seeks: [Float] = []
    let bar = Waveform(peaks: [0.5, 1, 0.5], progress: 0.3) { seeks.append($0) }
    let h = UIHarness(size: SIMD2(300, 40)) { bar.frame(width: 300, height: 40) }
    h.click(at: SIMD2(75, 20))
    XCTAssertEqual(seeks.first ?? 0, 0.25, accuracy: 0.01)
  }
}
