import AppKit
import AVFoundation
import AVKit
import simd

/// What a `MediaPlayer` plays.
public enum MediaKind: String, Hashable, Sendable {
  case audio, video

  /// The kind of the file at `url`, by its type; audio for anything that is not a movie.
  public init(url: URL) {
    let type = UTType(filenameExtension: url.pathExtension)
    self = type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true ? .video : .audio
  }
}

/// What a `MediaPlayer` drives: an audio file (`AudioFilePlayback`), a video (`VideoFilePlayback`),
/// or a test's fake. Called on the player's window thread.
public protocol MediaPlayback: AnyObject {
  /// Seconds; 0 while unknown.
  var duration: Double { get }
  var currentTime: Double { get set }
  var isPlaying: Bool { get }
  /// 0 silent to 1.
  var volume: Float { get set }
  func play()
  func pause()
}

/// An audio file played with `AVAudioPlayer`. A file that cannot be read plays nothing, 0 long.
public final class AudioFilePlayback: MediaPlayback, @unchecked Sendable {
  private let player: AVAudioPlayer?

  public init(url: URL) {
    self.player = try? AVAudioPlayer(contentsOf: url)
    self.player?.prepareToPlay()
  }

  public var duration: Double { self.player?.duration ?? 0 }
  public var currentTime: Double {
    get { self.player?.currentTime ?? 0 }
    set { self.player?.currentTime = min(max(newValue, 0), self.duration) }
  }
  public var isPlaying: Bool { self.player?.isPlaying ?? false }
  public var volume: Float {
    get { self.player?.volume ?? 0 }
    set { self.player?.volume = newValue }
  }
  public func play() { self.player?.play() }
  public func pause() { self.player?.pause() }
}

/// A video played with `AVPlayer`, shown in AVKit's `AVPlayerView` with its own controls. Play,
/// pause and seeks go to the main thread, where the view uses the player.
public final class VideoFilePlayback: MediaPlayback, @unchecked Sendable {
  public let player: AVPlayer
  private let lock = NSLock()
  private var playing = false
  private var ended: (any NSObjectProtocol)?

  public init(url: URL) {
    self.player = AVPlayer(url: url)
    self.player.actionAtItemEnd = .pause
    self.ended = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.didPlayToEndTimeNotification, object: self.player.currentItem, queue: nil
    ) { [weak self] _ in self?.lock.withLock { self?.playing = false } }
  }

  deinit { if let ended { NotificationCenter.default.removeObserver(ended) } }

  public var duration: Double {
    let seconds = self.player.currentItem?.duration.seconds ?? 0
    return seconds.isFinite ? seconds : 0
  }
  public var currentTime: Double {
    get {
      let seconds = self.player.currentTime().seconds
      return seconds.isFinite ? seconds : 0
    }
    set {
      let player = self.player
      let time = CMTime(seconds: max(newValue, 0), preferredTimescale: 600)
      DispatchQueue.main.async { player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) }
    }
  }
  /// What was last asked for (the player starts on the main thread a moment later), until it
  /// reaches the end.
  public var isPlaying: Bool { self.lock.withLock { self.playing } }
  public var volume: Float {
    get { self.player.volume }
    set { let player = self.player; DispatchQueue.main.async { player.volume = newValue } }
  }
  public func play() {
    self.lock.withLock { self.playing = true }
    let player = self.player
    DispatchQueue.main.async { player.play() }
  }
  public func pause() {
    self.lock.withLock { self.playing = false }
    let player = self.player
    DispatchQueue.main.async { player.pause() }
  }
}

/// An audio file's loudness over its length, for a waveform.
public enum AudioWaveform {
  /// The peak of each of `buckets` equal parts of the file, 0 to 1, scaled so the loudest is 1.
  /// Empty when the file cannot be read. Reads the whole file: call it off the window's thread.
  public static func peaks(of url: URL, buckets: Int = 240) -> [Float] {
    guard buckets > 0, let file = try? AVAudioFile(forReading: url) else { return [] }
    let frames = AVAudioFrameCount(file.length)
    guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
          (try? file.read(into: buffer)) != nil, let channels = buffer.floatChannelData else { return [] }
    let count = Int(buffer.frameLength)
    var peaks = [Float](repeating: 0, count: buckets)
    for c in 0 ..< Int(buffer.format.channelCount) {
      let samples = channels[c]
      for i in 0 ..< count {
        let b = min(i * buckets / max(count, 1), buckets - 1)
        peaks[b] = max(peaks[b], abs(samples[i]))
      }
    }
    let top = peaks.max() ?? 0
    return top > 0 ? peaks.map { $0 / top } : peaks
  }
}

/// Draws a waveform: a rounded bar per peak, the played share in the accent, the rest in the
/// tertiary label. AIStudio's `Waveform`.
public enum WaveformDrawing {
  public static func draw(
    _ peaks: [Float], progress: Float, at origin: float2, size: float2, scale s: Float = 1, opacity: Float = 1,
    in renderer: Graphics2D
  ) {
    guard !peaks.isEmpty, size.x > 0, size.y > 0 else { return }
    let played = renderer.resolve(.accent).withAlpha(opacity)
    let rest = renderer.resolve(.tertiaryLabel).withAlpha(opacity)
    let w = size.x / Float(peaks.count)
    for (i, p) in peaks.enumerated() {
      let h = max(2 * s, min(max(p, 0), 1) * size.y)
      let at = float2(origin.x + Float(i) * w + w * 0.15, origin.y + (size.y - h) * 0.5)
      renderer.draw(
        roundedRect: at, size: float2(w * 0.7, h), radii: float4(repeating: w * 0.3),
        color: Float(i) / Float(peaks.count) < progress ? played : rest
      )
    }
  }
}

/// A waveform on its own: a history row's thumbnail, or a seek bar. A press or a drag on it
/// reports where, 0 to 1, to `onSeek`.
public final class Waveform: UIRenderableElement, Hittable {
  public private(set) var peaks: [Float]
  public private(set) var progress: Float
  public var onSeek: ((Float) -> Void)?

  public var onHover: ((Bool, Input) -> Void)? { nil }
  public var onTap: ((Input) -> Void)? { nil }
  public private(set) var onPress: ((Bool, Input) -> Void)?
  public private(set) var onDrag: ((Input) -> Void)?
  public var pointer: PointerHandlers?
  public var isHovered = false
  public var isPressed = false
  public private(set) var hitPosition = float2.zero
  public private(set) var hitSize = float2.zero

  public init(peaks: [Float], progress: Float = 0, onSeek: ((Float) -> Void)? = nil) {
    self.peaks = peaks
    self.progress = progress
    self.onSeek = onSeek
    super.init()
    self.onPress = { [unowned self] down, input in if down { self.seek(input) } }
    self.onDrag = { [unowned self] input in self.seek(input) }
  }

  private func seek(_ input: Input) {
    guard self.hitSize.x > 0 else { return }
    self.onSeek?(min(max((input.mousePosition.x - self.hitPosition.x) / self.hitSize.x, 0), 1))
  }

  public func setPeaks(_ value: [Float], _ context: UIContext) {
    guard value != self.peaks else { return }
    self.peaks = value
    context.invalidate(.render)
  }

  public func setProgress(_ value: Float, _ context: UIContext) {
    guard value != self.progress else { return }
    self.progress = value
    context.invalidate(.render)
  }

  public override func mount(_ context: UIContext) {
    context.registerRenderableView(self)
    context.registerHittableView(self)
  }

  public override func unmount(_ context: UIContext) {
    context.unregisterHittableView(self)
    context.unregisterRenderableView(self)
  }

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    simd_max(.zero, proposal.replacingUnspecified(with: float2(240, 28)))
  }
  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.hitSize = self.sizeThatFits(proposal)
    return self.hitSize
  }
  public override func getSize() -> float2 { self.hitSize }
  public override func calcPosition(_ position: float2) { self.hitPosition = position }
  public override var paintBounds: ClipRect? { ClipRect(position: self.hitPosition, size: self.hitSize) }

  public func hitTest(_ point: float2) -> Bool {
    let local = point - self.hitPosition
    return self.onSeek != nil && local.x >= 0 && local.y >= 0 && local.x < self.hitSize.x && local.y < self.hitSize.y
  }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let origin = effect.apply(to: self.hitPosition) - renderer.size * 0.5
    WaveformDrawing.draw(self.peaks, progress: self.progress, at: origin, size: self.hitSize * effect.scale,
                         scale: effect.scale, opacity: effect.opacity, in: renderer)
  }
}

/// Plays a video or an audio file: AIStudio's `VideoResultView`, `AudioResultView` and
/// `ChatAudioPlayer`. A video is AVKit's `AVPlayerView` (its own controls) in a `NativeView`. Audio
/// is drawn: its waveform (a press or a drag seeks), a play button, the time, the file's name;
/// under 96 points high, one compact row of the button, the waveform and the time. While it plays
/// it draws each frame; paused, it is idle.
///
///     MediaPlayer("Result", url: url)
///
/// Space plays or pauses (with focus). Guide: `docs/MediaViews.md`.
public final class MediaPlayer: SingleChildElement, AutomationLabelled {
  public static let registry = ElementRegistry<MediaPlayer>()

  public private(set) var label: String
  public private(set) var url: URL?
  public private(set) var kind: MediaKind
  public private(set) var playback: MediaPlayback
  public private(set) var isMuted: Bool
  /// The file's name under an audio player; nil leaves it out.
  public private(set) var name: String?

  /// Called when it starts or stops playing, or seeks.
  public var onStateChange: ((MediaPlayer) -> Void)?

  private var audio: MediaAudioView?
  private var host: NativeViewHost?
  private weak var context: UIContext?

  /// Plays the file at `url` (`kind` from its type when nil), from the start, `autoplay` at once.
  public convenience init(
    _ label: String = "Media", url: URL, kind: MediaKind? = nil, autoplay: Bool = false, muted: Bool = false
  ) {
    let kind = kind ?? MediaKind(url: url)
    let playback: MediaPlayback = kind == .video ? VideoFilePlayback(url: url) : AudioFilePlayback(url: url)
    self.init(label, playback: playback, kind: kind, url: url, name: url.lastPathComponent, muted: muted)
    if kind == .audio { self.readPeaks(url) }
    if autoplay { playback.play() }
  }

  /// Plays `playback`: an app's own, or a test's. `peaks` are an audio player's waveform.
  public init(
    _ label: String = "Media", playback: MediaPlayback, kind: MediaKind, url: URL? = nil, name: String? = nil,
    peaks: [Float] = [], muted: Bool = false
  ) {
    self.label = label
    self.url = url
    self.kind = kind
    self.playback = playback
    self.isMuted = muted
    self.name = name
    super.init()
    if muted { playback.volume = 0 }
    self.build(peaks: peaks)
  }

  private func build(peaks: [Float]) {
    switch self.kind {
    case .audio:
      let audio = MediaAudioView(self, peaks: peaks)
      self.audio = audio
      self.host = nil
      self.show(audio)
    case .video:
      self.audio = nil
      let player = UncheckedBox((self.playback as? VideoFilePlayback)?.player)
      let host = NativeViewHost(label: self.label, idealSize: CGSize(width: 480, height: 270)) {
        let view = AVPlayerView()
        view.player = player.value
        view.controlsStyle = .inline
        return view
      }
      self.host = host
      self.show(NativeView(host))
    }
  }

  /// The player's content: set before it mounts; replaced while mounted (another file, `setURL`) with the old one
  /// unmounted and the new one mounted, so nothing of the old file's stays registered with the window.
  private func show(_ content: UIElement) {
    if self.mounted, let context = self.context {
      self.setChild(content, context)
    } else {
      self.applyContent([content])
    }
  }

  package var automationLabel: String? { self.label }

  public func setLabel(_ value: String, _ context: UIContext) {
    guard value != self.label else { return }
    self.label = value
    if self.mounted { Self.registry.register(self, label: value) }
  }

  /// Plays another file, from the start, paused.
  public func setURL(_ value: URL, _ context: UIContext) {
    guard value != self.url else { return }
    self.playback.pause()
    let kind = MediaKind(url: value)
    self.url = value
    self.kind = kind
    self.name = value.lastPathComponent
    self.playback = kind == .video ? VideoFilePlayback(url: value) : AudioFilePlayback(url: value)
    if self.isMuted { self.playback.volume = 0 }
    self.build(peaks: [])
    if kind == .audio { self.readPeaks(value) }
    context.invalidateLayout(of: self)
  }

  /// Reads the waveform off this thread and hands it back to this one (the element's window's).
  private func readPeaks(_ url: URL) {
    let box = UncheckedBox(self.audio)
    let executor = CoreThreadState.current.executor
    DispatchQueue.global(qos: .userInitiated).async {
      let peaks = AudioWaveform.peaks(of: url)
      executor.post { box.value?.setPeaks(peaks) }
    }
  }

  public func setMuted(_ value: Bool, _ context: UIContext) {
    guard value != self.isMuted else { return }
    self.isMuted = value
    self.playback.volume = value ? 0 : 1
  }

  public override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
    Self.registry.register(self, label: self.label)
  }

  public override func unmount(_ context: UIContext) {
    Self.registry.unregister(self)
    self.playback.pause()
    self.context = nil
    super.unmount(context)
  }

  // MARK: Actions (the button's, Space's, the waveform's, automation's)

  public var duration: Double { self.playback.duration }
  public var position: Double { self.playback.currentTime }
  public var isPlaying: Bool { self.playback.isPlaying }
  /// The waveform's peaks (empty for a video, or until they are read).
  public var peaks: [Float] { self.audio?.peaks ?? [] }

  public func play() {
    guard !self.playback.isPlaying else { return }
    // At the end, from the start again.
    if self.duration > 0, self.position >= self.duration - 0.05 { self.playback.currentTime = 0 }
    self.playback.play()
    self.changed()
  }

  public func pause() {
    guard self.playback.isPlaying else { return }
    self.playback.pause()
    self.changed()
  }

  public func toggle() { if self.playback.isPlaying { self.pause() } else { self.play() } }

  /// Seeks to `seconds` from the start.
  public func seek(to seconds: Double) {
    self.playback.currentTime = min(max(seconds, 0), self.duration)
    self.changed()
  }

  /// Seeks to `fraction` (0 to 1) of the way through.
  public func seek(fraction: Double) { self.seek(to: min(max(fraction, 0), 1) * self.duration) }

  /// Whether `onStateChange` last heard it playing.
  private var reportedPlaying = false

  func changed() {
    self.reportedPlaying = self.playback.isPlaying
    self.audio?.refresh()
    self.onStateChange?(self)
  }

  /// It stopped by itself, at the end: told once.
  func stoppedIfReported() {
    guard self.reportedPlaying, !self.playback.isPlaying else { return }
    self.changed()
  }
}

/// A box for a value a `@Sendable` closure carries to the thread that owns it.
struct UncheckedBox<T>: @unchecked Sendable {
  let value: T
  init(_ value: T) { self.value = value }
}

/// An audio `MediaPlayer`'s drawing and input.
final class MediaAudioView: UIRenderableElement, Hittable, CanvasInputTarget, UIFrameObserver, AutomationItemSource {
  unowned let player: MediaPlayer
  private(set) var peaks: [Float]


  var onHover: ((Bool, Input) -> Void)? { nil }
  var onTap: ((Input) -> Void)? { nil }
  private(set) var onPress: ((Bool, Input) -> Void)?
  private(set) var onDrag: ((Input) -> Void)?
  var pointer: PointerHandlers?
  var isHovered = false
  var isPressed = false
  private(set) var hitPosition = float2.zero
  private(set) var hitSize = float2.zero
  private weak var context: UIContext?

  private var seeking = false
  private var wasPlaying = false
  private var shownTime = ""
  private var time: TextLayout?
  private var nameLayout: TextLayout?
  private var icons: [Bool: SVGIcon] = [:]

  init(_ player: MediaPlayer, peaks: [Float]) {
    self.player = player
    self.peaks = peaks
    super.init()
    self.onPress = { [unowned self] down, input in
      let view = input.mousePosition - self.hitPosition
      if down { self.press(at: view) } else { self.seeking = false }
    }
    self.onDrag = { [unowned self] input in
      guard self.seeking else { return }
      self.seek(at: input.mousePosition - self.hitPosition)
    }
  }

  func setPeaks(_ value: [Float]) {
    self.peaks = value
    self.context?.invalidate(.render)
  }

  func refresh() { self.context?.invalidate(.render) }

  override func mount(_ context: UIContext) {
    self.context = context

    context.registerRenderableView(self)
    context.registerHittableView(self)
    context.addFrameObserver(self)
  }

  override func unmount(_ context: UIContext) {
    context.removeFrameObserver(self)
    context.unregisterHittableView(self)
    context.unregisterRenderableView(self)
    self.context = nil
  }

  /// While playing, a redraw each frame; once, when it stops.
  func frameDidUpdate(_ input: Input, _ context: UIContext) {
    let playing = self.player.isPlaying
    if playing || playing != self.wasPlaying { context.invalidate(.render) }
    if playing != self.wasPlaying, !playing { self.player.stoppedIfReported() }
    self.wasPlaying = playing
  }

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    simd_max(.zero, proposal.replacingUnspecified(with: float2(480, 280)))
  }
  override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.hitSize = self.sizeThatFits(proposal)
    return self.hitSize
  }
  override func getSize() -> float2 { self.hitSize }
  override func calcPosition(_ position: float2) { self.hitPosition = position }
  override var paintBounds: ClipRect? { ClipRect(position: self.hitPosition, size: self.hitSize) }

  func hitTest(_ point: float2) -> Bool {
    let local = point - self.hitPosition
    return local.x >= 0 && local.y >= 0 && local.x < self.hitSize.x && local.y < self.hitSize.y
  }

  // MARK: Layout

  var compact: Bool { self.hitSize.y < 96 }

  /// The button's centre and diameter, the waveform's rect, the time's left edge and middle, in
  /// view points.
  struct Parts {
    var button: (centre: float2, diameter: Float)
    var wave: (origin: float2, size: float2)
    var time: float2
    var name: float2?
  }

  func parts(timeWidth: Float) -> Parts {
    let w = self.hitSize.x, h = self.hitSize.y
    if self.compact {
      let d: Float = 28
      return Parts(
        button: (float2(10 + d * 0.5, h * 0.5), d),
        wave: (float2(10 + d + 10, (h - 28) * 0.5), float2(max(w - (10 + d + 10) - 10 - 44 - 10, 0), 28)),
        time: float2(w - 10 - timeWidth, h * 0.5), name: nil
      )
    }
    let waveHeight = min(160, max(h - 120, 24))
    let total = waveHeight + 16 + 44 + 10 + 16
    let top = max((h - total) * 0.5, 0)
    let d: Float = 44
    let row = d + 16 + timeWidth
    let left = (w - row) * 0.5
    return Parts(
      button: (float2(left + d * 0.5, top + waveHeight + 16 + d * 0.5), d),
      wave: (float2(32, top), float2(max(w - 64, 0), waveHeight)),
      time: float2(left + d + 16, top + waveHeight + 16 + d * 0.5),
      name: float2(w * 0.5, top + waveHeight + 16 + d + 10 + 8)
    )
  }

  // MARK: Input

  private func press(at view: float2) {
    let parts = self.parts(timeWidth: self.time?.size.x ?? 60)
    if simd_distance(view, parts.button.centre) <= parts.button.diameter * 0.5 + 2 {
      self.player.toggle()
      return
    }
    let wave = parts.wave
    if view.x >= wave.origin.x, view.x <= wave.origin.x + wave.size.x, view.y >= wave.origin.y - 6,
       view.y <= wave.origin.y + wave.size.y + 6 {
      self.seeking = true
      self.seek(at: view)
    }
  }

  private func seek(at view: float2) {
    let wave = self.parts(timeWidth: self.time?.size.x ?? 60).wave
    guard wave.size.x > 0 else { return }
    self.player.seek(fraction: Double((view.x - wave.origin.x) / wave.size.x))
  }

  func handleScroll(_ input: Input) -> Bool { false }
  func beginMiddleDrag(at point: float2) {}
  func moveMiddleDrag(to point: float2) {}

  func handleCanvasKey(_ press: KeyPress, captured: Bool) -> Bool {
    guard press.phase == .down, !captured, press.modifiers.intersection([.command, .control, .option]).isEmpty,
          press.characters == " " else { return false }
    self.player.toggle()
    return true
  }

  // MARK: Drawing

  static func format(_ seconds: Double, tenths: Bool) -> String {
    let s = max(seconds.isFinite ? seconds : 0, 0)
    let minutes = Int(s) / 60
    if tenths {
      let t = Int((s * 10).rounded(.down))
      let secs = (t / 10) % 60
      return "\(minutes):\(secs < 10 ? "0" : "")\(secs).\(t % 10)"
    }
    let secs = Int(s) % 60
    return "\(minutes):\(secs < 10 ? "0" : "")\(secs)"
  }

  private static func line(_ text: String, _ font: TextFont) -> TextLayout {
    layoutText(
      runs: [TextRunInput(string: text, style: TextRunStyle(font: font))], paragraph: TextParagraph(lineLimit: 1),
      maxSize: float2(.greatestFiniteMagnitude, .greatestFiniteMagnitude), keepsFirstLine: true
    )
  }

  /// The time's words: "0:01.2 / 0:04.0", or compact the position while it plays, else the length.
  var timeText: String {
    let p = self.player.position, d = self.player.duration
    if self.compact { return Self.format(self.player.isPlaying || p > 0 ? p : d, tenths: false) }
    return "\(Self.format(p, tenths: true)) / \(Self.format(d, tenths: true))"
  }

  override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0, self.hitSize.min() > 0 else { return }
    let s = effect.scale
    let opacity = effect.opacity
    let origin = effect.apply(to: self.hitPosition) - renderer.size * 0.5
    let type = Theme.current.typography
    // Shaped again only when the words change: ten times a second while playing.
    let text = self.timeText
    if text != self.shownTime || self.time == nil {
      let font = self.compact ? type.footnote : type.title3
      self.time = Self.line(text, font)
      self.shownTime = text
    }
    guard let time = self.time else { return }
    let parts = self.parts(timeWidth: time.size.x)
    let progress = self.player.duration > 0 ? Float(self.player.position / self.player.duration) : 0
    if self.compact {
      renderer.draw(roundedRect: origin, size: self.hitSize * s, radii: float4(repeating: renderer.theme.radii.md * s),
                    color: renderer.resolve(.controlBackground).withAlpha(opacity))
    }
    WaveformDrawing.draw(self.peaks, progress: progress, at: origin + parts.wave.origin * s, size: parts.wave.size * s,
                         scale: s, opacity: opacity, in: renderer)

    // The button: the accent's circle, play or pause in the accent's foreground.
    let d = parts.button.diameter * s
    let c = origin + parts.button.centre * s
    renderer.draw(roundedRect: c - d * 0.5, size: float2(repeating: d), radii: float4(repeating: d * 0.5),
                  color: renderer.resolve(.accent).withAlpha(opacity))
    let playing = self.player.isPlaying
    if self.icons[playing] == nil { self.icons[playing] = SVGIcon.source((playing ? ThemeIcon.pause : .play).svg) }
    if let icon = self.icons[playing] {
      let glyph = d * 0.42
      let at = c - glyph * 0.5 + float2(playing ? 0 : glyph * 0.08, 0)
      let foreground = renderer.resolve(.accentForeground).withAlpha(opacity)
      renderer.draw(icon: icon, at: at, size: float2(repeating: glyph), clipMin: at - 1, clipMax: at + glyph + 1) { _ in foreground }
    }

    renderer.draw(textLayout: time, at: origin + float2(parts.time.x, parts.time.y - time.size.y * 0.5) * s,
                  color: renderer.resolve(.secondaryLabel).withAlpha(opacity), scale: s)
    if let at = parts.name, let name = self.player.name {
      if self.nameLayout == nil { self.nameLayout = Self.line(name, type.subheadline) }
      if let layout = self.nameLayout {
        renderer.draw(textLayout: layout, at: origin + float2(at.x - layout.size.x * 0.5, at.y - layout.size.y * 0.5) * s,
                      color: renderer.resolve(.tertiaryLabel).withAlpha(opacity), scale: s)
      }
    }
  }

  // MARK: Automation

  /// The button (`Play` or `Pause`, type `MediaPlayButton`) and the waveform (`label waveform`,
  /// type `Waveform`, value the position as a share), in window points.
  func automationItems() -> [AutomationItem] {
    guard self.mounted, self.hitSize.min() > 0 else { return [] }
    let parts = self.parts(timeWidth: self.time?.size.x ?? 60)
    let key = "media:\(self.player.label)"
    let r = parts.button.diameter * 0.5
    let b = self.hitPosition + parts.button.centre - r
    let w = self.hitPosition + parts.wave.origin
    let progress = self.player.duration > 0 ? self.player.position / self.player.duration : 0
    return [
      AutomationItem(
        key: "\(key).button", type: "MediaPlayButton", label: self.player.isPlaying ? "Pause" : "Play",
        value: .bool(self.player.isPlaying), bounds: float4(b.x, b.y, r * 2, r * 2), visible: true, enabled: true,
        selected: nil, focused: false, depth: 0, parent: nil, actions: ["click"]
      ),
      AutomationItem(
        key: "\(key).waveform", type: "Waveform", label: "\(self.player.label) waveform", value: .number(progress),
        bounds: float4(w.x, w.y, parts.wave.size.x, parts.wave.size.y), visible: true, enabled: true, selected: nil,
        focused: false, depth: 0, parent: nil, actions: ["click", "drag"]
      ),
    ]
  }
}
