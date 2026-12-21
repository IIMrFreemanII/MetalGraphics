import AppKit
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import MetalGraphicsTesting
import simd
import XCTest

/// `NativeView` places its host's view where layout puts it, cut to the clip around it, and
/// hides it on a frame that does not draw it. Headless: the host records the placement
/// (`NativeViewHost.placement`); the main-thread side is tested against a real `MetalWindowView`.
@MainActor
final class NativeViewTests: XCTestCase {
  private func host(_ label: String = "Native") -> NativeViewHost {
    NativeViewHost(label: label, idealSize: CGSize(width: 120, height: 80)) { NSView() }
  }

  private func rect(_ element: NativeView) -> CGRect {
    CGRect(x: CGFloat(element.position.x), y: CGFloat(element.position.y),
           width: CGFloat(element.size.x), height: CGFloat(element.size.y))
  }

  func testItGoesWhereLayoutPutsIt() throws {
    let host = self.host()
    let harness = UIHarness { VStack { NativeView(host).frame(width: 100, height: 50) } }
    let element = try XCTUnwrap(harness.first(NativeView.self))
    let placement = try XCTUnwrap(host.placement)
    XCTAssertEqual(placement.frame, self.rect(element))
    XCTAssertEqual(placement.clip, placement.frame)
    XCTAssertEqual(placement.opacity, 1)
  }

  func testWithNoSizeOfferedItTakesTheHostsIdealSize() throws {
    let host = self.host()
    let harness = UIHarness { VStack { NativeView(host).fixedSize(); Spacer() } }
    let element = try XCTUnwrap(harness.first(NativeView.self))
    XCTAssertEqual(element.size, float2(120, 80))
  }

  func testAScrollViewCutsItAndHidesItOnceScrolledOut() throws {
    let host = self.host()
    let harness = UIHarness(size: float2(200, 300)) {
      VStack(spacing: 0) {
        ScrollView(.vertical) {
          VStack(spacing: 0) {
            Rectangle(.accent).frame(height: 100)
            NativeView(host).frame(height: 100)
            Rectangle(.accent).frame(height: 400)
          }
        }
        .frame(width: 200, height: 150)
        Spacer()
      }
    }
    // The scroll view shows 0…150: the view, at 100…200, shows its top half.
    let first = try XCTUnwrap(host.placement)
    XCTAssertEqual(first.frame.minY, 100, accuracy: 0.5)
    XCTAssertEqual(first.clip.minY, 100, accuracy: 0.5)
    XCTAssertEqual(first.clip.height, 50, accuracy: 0.5)
    XCTAssertEqual(first.clip.width, first.frame.width)

    // Scrolled 120 down: the view at -20…80, cut at the scroll view's top.
    harness.scroll(by: float2(0, -120), at: float2(100, 75))
    _ = harness.settle()
    let scrolled = try XCTUnwrap(host.placement)
    XCTAssertEqual(scrolled.frame.minY, -20, accuracy: 0.5)
    XCTAssertEqual(scrolled.clip.minY, 0, accuracy: 0.5)
    XCTAssertEqual(scrolled.clip.height, 80, accuracy: 0.5)

    // Past it: not drawn, hidden.
    harness.scroll(by: float2(0, -200), at: float2(100, 75))
    _ = harness.settle()
    XCTAssertNil(host.placement)
  }

  func testItFadesWithTheTreeAndHidesAtNoOpacity() throws {
    let host = self.host()
    let faded = NativeView(host).frame(width: 100, height: 50).opacity(0.5)
    let harness = UIHarness { faded }
    XCTAssertEqual(try XCTUnwrap(host.placement).opacity, 0.5, accuracy: 0.001)
    faded.setOpacity(0, harness.context)
    harness.step()
    XCTAssertNil(host.placement)
  }

  func testUnmountedItIsHidden() throws {
    let host = self.host()
    let harness = UIHarness { NativeView(host).frame(width: 100, height: 50) }
    XCTAssertNotNil(host.placement)
    harness.root.setChild(Text("Gone"), harness.context)
    harness.step()
    XCTAssertNil(host.placement)
  }

  /// An unchanged frame posts nothing: the host's placement is requested once.
  func testARedrawThatMovesNothingRequestsNothing() throws {
    let host = self.host()
    let harness = UIHarness { NativeView(host).frame(width: 100, height: 50) }
    let first = host.placement
    XCTAssertFalse(host.request(first))
    harness.context.invalidate(.render)
    harness.step()
    XCTAssertEqual(host.placement, first)
  }

  func testAutomationFindsItByTheHostsLabel() throws {
    let harness = UIHarness { NativeView(self.host("Docs")).frame(width: 100, height: 50) }
    let element = try XCTUnwrap(harness.first(NativeView.self))
    XCTAssertEqual(element.automationLabel, "Docs")
  }

  /// A frame that runs without drawing (automation settling a window before it reads it) leaves
  /// the view where it is: only a frame that drew decides what shows.
  func testAFrameThatDrawsNothingKeepsTheViewShown() throws {
    let host = self.host()
    let app = HeadlessApp(scenes: [RetainedScene("Native", id: "native") { _ in NativeView(host).frame(width: 100, height: 50) }])
    defer { app.close() }
    let window = try XCTUnwrap(app.launch())
    app.step()
    XCTAssertNotNil(host.placement)
    window.renderer.uiContext.invalidate(.render)
    window.renderer.automationFrame()
    XCTAssertNotNil(host.placement, "a frame with no render hid the view")
  }

  // MARK: - Main thread

  /// On main the view goes into a clipping container in the window's view: the container at
  /// the shown part, the view offset inside it so its own origin stays where layout put it.
  func testAppliedTheViewSitsInAContainerCutToTheClip() throws {
    let native = NSView()
    let host = NativeViewHost(native)
    let windowView = MetalWindowView(handle: WindowHandle(name: "test"))
    windowView.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    let frame = CGRect(x: 20, y: -30, width: 200, height: 100)
    let clip = CGRect(x: 20, y: 0, width: 200, height: 70)
    XCTAssertTrue(host.request(NativeViewPlacement(frame: frame, clip: clip, opacity: 0.8)))
    host.apply(in: windowView)

    let container = try XCTUnwrap(native.superview)
    XCTAssertTrue(container.superview === windowView)
    XCTAssertEqual(container.frame, clip)
    XCTAssertEqual(native.frame, CGRect(x: 0, y: -30, width: 200, height: 100))
    XCTAssertEqual(container.alphaValue, 0.8, accuracy: 0.001)
    XCTAssertTrue(host.isShown)
    XCTAssertEqual(host.lag.placements, 1)

    XCTAssertTrue(host.request(nil))
    host.apply(in: windowView)
    XCTAssertTrue(container.isHidden)
    XCTAssertFalse(host.isShown)
  }

  /// A press in the container outside the view (rounding at its edge) goes to the tree, not to
  /// the container.
  func testTheContainerTakesNoClicksOfItsOwn() throws {
    let native = NSView()
    let host = NativeViewHost(native)
    let windowView = MetalWindowView(handle: WindowHandle(name: "test"))
    windowView.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    _ = host.request(NativeViewPlacement(
      frame: CGRect(x: 10, y: 10, width: 100, height: 100), clip: CGRect(x: 10, y: 10, width: 100, height: 100), opacity: 1))
    host.apply(in: windowView)
    let container = try XCTUnwrap(native.superview)
    XCTAssertTrue(container.hitTest(NSPoint(x: 50, y: 50)) === native)
    native.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
    XCTAssertNil(container.hitTest(NSPoint(x: 90, y: 90)))
  }

  /// An app that drops its host (a chat closing a web page) takes its container and view out of
  /// the window; a hit test in the window after it, which used to read the gone host, finds
  /// neither.
  func testAReleasedHostTakesItsContainerOutOfTheWindow() throws {
    let windowView = MetalWindowView(handle: WindowHandle(name: "test"))
    windowView.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
    let native = NSView()
    let before = windowView.subviews.count
    weak var container: NSView?
    weak var released: NativeViewHost?
    do {
      let host = NativeViewHost(native)
      let placed = CGRect(x: 10, y: 10, width: 100, height: 100)
      _ = host.request(NativeViewPlacement(frame: placed, clip: placed, opacity: 1))
      host.apply(in: windowView)
      _ = host.request(nil)
      host.apply(in: windowView)
      container = native.superview
      released = host
      XCTAssertTrue(container?.superview === windowView)
    }
    XCTAssertNil(released)
    XCTAssertNil(native.superview?.superview)
    XCTAssertEqual(windowView.subviews.count, before)
    XCTAssertNil(container?.superview)
    XCTAssertFalse(windowView.hitTest(NSPoint(x: 50, y: 50)) === native)
  }

  // MARK: - Focus

  /// Another view in the window taking the keyboard (here, the harness's stand-in for it)
  /// leaves no field in the tree focused, so no caret or focus ring stays behind.
  func testLosingFirstResponderDropsTheTreesFocus() throws {
    var name = ""
    let harness = UIHarness { TextField("Name", text: Binding(get: { name }, set: { name = $0 })) }
    harness.click(on: try XCTUnwrap(harness.first(FocusableElement.self)))
    XCTAssertNotNil(harness.context.focused)
    harness.resignFirstResponder()
    XCTAssertNil(harness.context.focused)
  }

  /// The view sends it once AppKit has made another view first responder; not when the view
  /// leaves its window.
  func testTheViewSaysWhenAnotherViewTakesTheKeyboard() async throws {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    let content = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
    window.contentView = content
    let view = MetalWindowView(handle: WindowHandle(name: "test"))
    view.frame = CGRect(x: 0, y: 0, width: 300, height: 150)
    let field = NSTextField(frame: CGRect(x: 0, y: 160, width: 300, height: 24))
    content.addSubview(view)
    content.addSubview(field)
    XCTAssertTrue(window.makeFirstResponder(view))
    var events: [InputEvent] = []
    view.handle.takeEvents(into: &events)
    events.removeAll()

    XCTAssertTrue(window.makeFirstResponder(field))
    await Task.yield()
    try await Task.sleep(nanoseconds: 50_000_000)
    view.handle.takeEvents(into: &events)
    XCTAssertTrue(events.contains { if case .resignFirstResponder = $0 { true } else { false } })

    // Taken back, then the view leaves the window: nothing.
    XCTAssertTrue(window.makeFirstResponder(view))
    events.removeAll()
    view.handle.takeEvents(into: &events)
    events.removeAll()
    view.removeFromSuperview()
    try await Task.sleep(nanoseconds: 50_000_000)
    view.handle.takeEvents(into: &events)
    XCTAssertFalse(events.contains { if case .resignFirstResponder = $0 { true } else { false } })
  }
}
