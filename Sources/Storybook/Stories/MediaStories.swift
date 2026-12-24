import AVFoundation
import CoreImage
import ImageIO
import MetalGraphicsLib

/// AIStudio's viewers: a zoomable image and a compare view, a mask painter, a media player and a
/// waveform. And the Renderer's picture of a sound.
enum MediaStories {
  static let all: [ComponentStories] = [imageViewer, maskPainter, mediaPlayer, waveform, spectrum]

  /// The wallpaper as A; as B the same in black and white; and their difference.
  static let photo: CGImage? = {
    guard let url = Bundle.module.url(forResource: "wallpaper", withExtension: "png"),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }()
  static let mono: CGImage? = photo.flatMap { image in
    let filtered = CIImage(cgImage: image).applyingFilter("CIPhotoEffectNoir")
    return CIContext().createCGImage(filtered, from: filtered.extent)
  }
  static let photoTexture = photo.flatMap { ImageManager.shared.texture(for: $0) }
  static let monoTexture = mono.flatMap { ImageManager.shared.texture(for: $0) }
  static let differenceTexture: BitmapTexture? = {
    guard let photo, let mono, let difference = ImageDifference.make(photo, mono) else { return nil }
    return ImageManager.shared.texture(for: difference)
  }()

  /// Three seconds of a rising and falling tone, written once to the temporary folder.
  static let toneURL: URL = {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("storybook-tone.wav")
    if FileManager.default.fileExists(atPath: url.path) { return url }
    let rate = 22_050.0
    let frames = AVAudioFrameCount(rate * 3)
    guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
          let file = try? AVAudioFile(forWriting: url, settings: format.settings) else { return url }
    buffer.frameLength = frames
    let samples = buffer.floatChannelData![0]
    for i in 0 ..< Int(frames) {
      let t = Double(i) / rate
      let envelope = 0.15 + 0.85 * abs(sin(t * .pi * 1.3)) * (0.6 + 0.4 * sin(t * 7))
      samples[i] = Float(sin(2 * .pi * (220 + 110 * t) * t) * envelope * 0.5)
    }
    try? file.write(from: buffer)
    return url
  }()

  static let tonePeaks = AudioWaveform.peaks(of: toneURL)

  static let imageViewer = ComponentStories(
    .media, "ImageViewer", summary: "A zoomable, pannable image, and two compared: split by a divider, side by side, or their difference. Scroll or drag to pan, ⌘-scroll or pinch to zoom round the pointer, double-click for 2×, F to fit, 0 for actual size; in split, drag on the image to move the divider. Controlled: the zoom and the split are bindings.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Media/ImageViewer.swift",
    args: [
      ArgType("mode", .options(ImageViewerMode.allCases.map(\.rawValue)), .option("single"), "How it shows the images."),
      ArgType("zoom", .number(0.25 ... 8, step: 0.25), .number(1), "The zoom, 1 fitted: a binding."),
      ArgType("split", .number(0 ... 1, step: 0.05), .number(0.5), "The divider in split mode: a binding."),
    ],
    stories: [
      Story("Image", layout: .padded),
      Story("Split", layout: .padded, ["mode": .option("split")]),
      Story("Side by side", layout: .padded, ["mode": .option("sideBySide")]),
      Story("Difference", layout: .padded, ["mode": .option("difference")]),
      Story("Zoomed in", layout: .padded, ["zoom": .number(3)]),
    ],
    render: { args, context in
      let viewer = ImageViewer(
        "Photo", image: photoTexture, compare: monoTexture, difference: differenceTexture,
        mode: ImageViewerMode(rawValue: args.option("mode")) ?? .single,
        zoom: ImageViewerZoom(zoom: Float(args.number("zoom"))), split: Float(args.number("split"))
      )
      viewer.onZoomChange = { zoom in context.write("zoom", .number((Double(zoom.zoom) * 100).rounded() / 100)) }
      viewer.onSplitChange = { split in context.write("split", .number((Double(split) * 100).rounded() / 100)) }
      viewer.onBackgroundTap = context.action("background tap")
      return viewer.frame(width: 640, height: 340).background(.groupedBackground).border(.separator, width: 0.5)
    },
    snippet: { args in
      "ImageViewer(\"Photo\", image: a, compare: b, difference: difference, mode: .\(args.option("mode")),\n            zoom: $zoom, split: $split)"
    }
  )

  static let maskPainter = ComponentStories(
    .media, "MaskPainter", summary: "Paints an inpainting mask over an image: white regenerates, black stays. Drag to paint a stroke, the brush's ring under the pointer; erasing paints it away. Each stroke is reported on release, one undo step; Undo and Clear are the app's.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Media/MaskPainter.swift",
    args: [
      ArgType("brush", .number(0.01 ... 0.25, step: 0.01), .number(0.06), "The brush's width, a share of the image's."),
      ArgType("erasing", .bool, .bool(false), "The eraser instead of the brush."),
      ArgType("painted", .bool, .bool(true), "Starts with two strokes."),
    ],
    stories: [
      Story("Painted", layout: .padded),
      Story("Empty", layout: .padded, ["painted": .bool(false)]),
      Story("Eraser", layout: .padded, ["erasing": .bool(true)]),
    ],
    render: { args, context in
      var strokes: [MaskStroke] = args.bool("painted") ? [
        MaskStroke(points: (0 ... 20).map { i in SIMD2(0.3 + Float(i) * 0.02, 0.35 + 0.1 * sin(Float(i) * 0.4)) }, width: 0.08),
        MaskStroke(points: [SIMD2(0.62, 0.62), SIMD2(0.7, 0.66), SIMD2(0.78, 0.6)], width: 0.12),
      ] : []
      let painter = MaskPainter("Mask", image: photoTexture, strokes: strokes, brush: Float(args.number("brush")),
                                erasing: args.bool("erasing"))
      let log = context.action("stroke", String.self)
      painter.onStroke = { [unowned painter] stroke in
        log("\(stroke.points.count) points, \(stroke.erase ? "erase" : "paint")")
        strokes.append(stroke)
        if let ui = painter.context { painter.setStrokes(strokes, ui) }
      }
      let undo = Button("Undo Stroke") { [unowned painter] in
        guard !strokes.isEmpty else { return }
        strokes.removeLast()
        if let ui = painter.context { painter.setStrokes(strokes, ui) }
      }.buttonStyle(.bordered)
      let clear = Button("Clear") { [unowned painter] in
        strokes = []
        if let ui = painter.context { painter.setStrokes(strokes, ui) }
      }.buttonStyle(.bordered)
      return VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) { undo; clear }
        painter.frame(width: 640, height: 300).background(.contentBackground).border(.separator, width: 0.5)
      }
    },
    snippet: { args in
      "MaskPainter(\"Mask\", image: texture, strokes: self.strokes, brush: \(args.number("brush")), erasing: \(args.bool("erasing"))) { stroke in\n  self.strokes.append(stroke)\n}\n// to save: MaskRaster.render(strokes: strokes, width: w, height: h)"
    }
  )

  static let mediaPlayer = ComponentStories(
    .media, "MediaPlayer", summary: "Plays an audio file (its waveform, a play button, the time; a press or drag on the waveform seeks; Space plays or pauses) or a video (AVKit's player in a native view). Under 96 points high it is one compact row. Idle while paused.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Media/MediaPlayer.swift",
    args: [
      ArgType("compact", .bool, .bool(false), "A chat's row: 320 by 40."),
      ArgType("muted", .bool, .bool(false), "Plays silently."),
    ],
    stories: [
      Story("Audio", layout: .padded),
      Story("Compact", layout: .padded, ["compact": .bool(true)]),
    ],
    render: { args, context in
      // The waveform read up front, so the first frame has it.
      let player = MediaPlayer(
        "Tone", playback: AudioFilePlayback(url: toneURL), kind: .audio, url: toneURL, name: toneURL.lastPathComponent,
        peaks: tonePeaks, muted: args.bool("muted")
      )
      let log = context.action("state", String.self)
      player.onStateChange = { p in log(p.isPlaying ? "playing" : "paused at \((p.position * 10).rounded() / 10)") }
      if args.bool("compact") { return player.frame(width: 320, height: 40) }
      return player.frame(width: 560, height: 300).background(.contentBackground).border(.separator, width: 0.5)
    },
    snippet: { _ in "MediaPlayer(\"Tone\", url: url)" }
  )

  static let waveform = ComponentStories(
    .media, "Waveform", summary: "An audio file's loudness as bars, the played share in the accent: a history row's thumbnail, or a seek bar (a press or a drag reports where).",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Media/MediaPlayer.swift",
    args: [ArgType("progress", .number(0 ... 1, step: 0.05), .number(0.4), "The played share: a binding.")],
    stories: [Story("Seek bar", layout: .padded)],
    render: { args, context in
      let peaks = (0 ..< 60).map { i in Float(0.2 + 0.8 * abs(sin(Double(i) * 0.37) * cos(Double(i) * 0.11))) }
      let bar = Waveform(peaks: peaks, progress: Float(args.number("progress")))
      bar.onSeek = { p in context.write("progress", .number((Double(p) * 100).rounded() / 100)) }
      return bar.frame(width: 320, height: 32)
    },
    snippet: { args in "Waveform(peaks: peaks, progress: \(args.number("progress"))) { fraction in player.seek(fraction: fraction) }" }
  )

  /// An engine that goes up through two gears: its firing with three overtones, and a hiss.
  static let engineSpectrum: SpectrumStore = {
    let store = SpectrumStore(rows: 160, columns: 400, seconds: 10, hertz: 25...16_000)
    for n in 0 ..< 400 {
      let u = Double(n) / 400, turns = u < 0.5 ? 25 + 160 * u : 60 + 90 * (u - 0.5)
      let column = (0 ..< 160).map { r -> Float in
        let hertz = 25 * pow(640, Double(r) / 159)
        var power = pow(10, 3.2 + 0.6 * sin(Double(n * 31 + r * 17)) - abs(log2(hertz / 2000)) * 0.4)
        for k in 1 ... 4 { power += pow(10, 9.6 - Double(k)) * exp(-pow(log2(hertz / (turns * 2 * Double(k))) * 24, 2)) }
        return Float(10 * log10(power))
      }
      store.append(column, marks: [.init("Turns", hertz: turns), .init("Firing", hertz: turns * 2)])
    }
    return store
  }()
  static let spectrum = ComponentStories(
    .media, "SpectrumView", summary: "A sound's last moments: time to the right, frequencies upwards as on a piano, the louder the stronger. Lines follow what should be heard. It is drawn only when a column comes.",
    source: "Sources/MetalGraphicsLib/RetainedModeUI/Media/SpectrumView.swift",
    args: [ArgType("silent", .bool, .bool(false), "Before anything was heard.")],
    stories: [Story("Engine", layout: .padded), Story("Silent", layout: .padded, ["silent": .bool(true)])],
    render: { args, _ in
      let store = args.bool("silent") ? SpectrumStore(rows: 160, columns: 400, seconds: 10, hertz: 25...16_000) : engineSpectrum
      return SpectrumView("Spectrum", store).frame(width: 480, height: 200).border(.separator, width: 0.5)
    },
    snippet: { _ in "let store = SpectrumStore(rows: 160, columns: 400, seconds: 10, hertz: 25...16_000)\nSpectrumView(\"Spectrum\", store)\n// from any thread: store.append(levels, marks: [.init(\"Firing\", hertz: 120)])" }
  )
}
