import Foundation
import ImmediateBridge
import ImmediateUI
import MetalGraphicsLib

/// A part of the window rebuilt from the session when what it shows changes: `key` reads what it
/// depends on, `build` makes its content. Built on the window's thread.
final class SessionSlot<Key: Equatable>: SingleChildElement {
  private let key: () -> Key
  private let build: () -> UIElement
  private var shown: Key
  private weak var context: UIContext?

  init(key: @escaping () -> Key, build: @escaping () -> UIElement) {
    self.key = key
    self.build = build
    self.shown = key()
    super.init()
    self.child = build()
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    ProfilerSession.changes.add(self, token: 0)
  }

  override func unmount(_ context: UIContext) {
    ProfilerSession.changes.remove(self)
    self.context = nil
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    let key = self.key()
    guard key != self.shown else { return }
    self.shown = key
    self.setChild(self.build(), context)
  }
}

/// An immediate region that draws again when the session changes, and otherwise only for input:
/// the window goes idle when nothing changes.
final class SessionRegion: SingleChildElement {
  /// Lets the region's frame put the region back to `.onDemand` after the one the session asked for.
  private final class Link {
    weak var region: ImmediateRegion?
  }

  private let region: ImmediateRegion
  private weak var context: UIContext?

  init(_ body: @escaping (ImmediateContext, ProfilerSession) -> Void) {
    let link = Link()
    self.region = ImmediateRegion(mode: .onDemand) { ui in
      link.region?.mode = .onDemand
      body(ui, ProfilerSession.shared)
    }
    link.region = self.region
    super.init()
    self.child = self.region
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    ProfilerSession.changes.add(self, token: 0)
  }

  override func unmount(_ context: UIContext) {
    ProfilerSession.changes.remove(self)
    self.context = nil
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    // One frame in `.continuous` mode: the region's frame resets it.
    self.region.mode = .continuous
    context.requestFrame()
  }
}

/// A retained element that updates its own parts when the session changes.
class SessionObserver: SingleChildElement {
  private(set) weak var context: UIContext?

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    ProfilerSession.changes.add(self, token: 0)
  }

  override func unmount(_ context: UIContext) {
    ProfilerSession.changes.remove(self)
    self.context = nil
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    self.sessionDidChange(context)
  }

  /// The session changed: update what shows it.
  func sessionDidChange(_ context: UIContext) {}
}

/// Records where layout put its content: the title row's controls, so the gaps between them can
/// be reported as window drag regions.
final class TitleProbe: SingleChildElement {
  private(set) var origin = SIMD2<Float>.zero
  private(set) var extent = SIMD2<Float>.zero
  private let clearsTrafficLights: Bool

  /// `clearsTrafficLights`: placed no further left than the window keeps for them.
  init(_ content: UIElement, clearsTrafficLights: Bool = false) {
    self.clearsTrafficLights = clearsTrafficLights
    super.init()
    self.child = content
  }

  override func calcSize(_ proposal: ProposedSize) -> SIMD2<Float> {
    self.extent = super.calcSize(proposal)
    return self.extent
  }

  override func calcPosition(_ position: SIMD2<Float>) {
    var position = position
    if self.clearsTrafficLights { position.x = max(position.x, TitleBarInsets.current.leading) }
    self.origin = position
    super.calcPosition(position)
  }
}

/// Runs `body` on a background queue: connecting, starting and stopping a recording wait for the
/// app's reply, which a window's thread should not. A failure becomes the session's notice.
func inBackground(_ session: ProfilerSession = .shared, _ body: @escaping @Sendable () throws -> Void) {
  DispatchQueue.global(qos: .userInitiated).async {
    do {
      try body()
      session.setNotice(nil)
    } catch {
      session.setNotice("\(error)")
    }
  }
}

/// Runs `body` on the main thread, where AppKit panels belong: at once when already there.
func onMain(_ body: @escaping @MainActor () -> Void) {
  if Thread.isMainThread { MainActor.assumeIsolated(body) } else { DispatchQueue.main.async { MainActor.assumeIsolated(body) } }
}

/// The builder's input for elements made in a loop (`for` is not allowed in a builder body):
/// `VStack(spacing: 6, content: elements(items))`.
func elements(_ items: [UIElement]) -> () -> [UIElement] { { items } }
