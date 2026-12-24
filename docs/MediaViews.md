# Media views

Four retained elements for looking at results and one for looking at sound. The four were built for AIStudio's results pane, viewer and
mask editor (`../AIStudio/docs/metalgraphics-migration-plan.md`, phase 2):
- `ImageViewer`: zoom, pan and compare.
- `MaskPainter`: paints an inpainting mask.
- `MediaPlayer`: plays audio or video.
- `Waveform`: draws an audio file's loudness.
- `SpectrumView`: draws what is heard, by frequency, as it goes on (built for the Renderer).

Their stories are in the Storybook's *Media* group (`Sources/Storybook/Stories/MediaStories.swift`).

Images come in as `BitmapTexture`s. Upload one once with
`ImageManager.shared.texture(for: cgImage)` (or `texture(for: nsImage)`,
`texture(named:bundle:)`) and keep it as long as it is shown.

## ImageViewer

```swift
@Component
final class Viewer: SingleChildElement {
  @State var zoom: ImageViewerZoom = .fitted
  @State var split: Float = 0.5

  @UIElementBuilder var body: [UIElement] {
    ImageViewer("Result", image: self.texture, compare: self.other, mode: .split, zoom: $zoom, split: $split)
  }
}
```

AIStudio's `ZoomableImage` and `CompareView` in one element.

**How it draws.** The image is fitted in the view with `padding` (24) round it. A small image is
blown up to fill the view unless `upscale` is false. It sits under the popover shadow and is
sampled nearest past twice actual size, so pixels stay crisp.

**The zoom** is `ImageViewerZoom`:
- `zoom` is 1 when fitted, and `offset` moves the image from the view's middle.
- The viewer's `fit` (points per image pixel when fitted) makes the true scale `zoom × fit`;
  `percent(fit:)` gives it as a percentage.
- The zoom runs from a quarter of the fitted size to 16 times actual size.
- A step is ×1.25 and lands on actual size when it passes it.
- A pan keeps 60 points of the image in view.
- At the fitted size or smaller, the image is centred again.

**Modes** (`ImageViewerMode`):

| Mode | Shows |
| --- | --- |
| `.single` | the image |
| `.split` | A left of a divider, B (`compare`, stretched to A's frame) right of it; a press or a drag on the image moves the divider (`split`, 0 to 1); "A" and "B" in tooltip glass in the bottom corners |
| `.sideBySide` | both, each fitted in its half, unzoomed |
| `.difference` | `difference`, which the app makes with `ImageDifference.make(a, b)` (\|A − B\| ×4, CoreImage) off the window's thread; until it arrives, "Working out the difference…" |

| Input | Does |
| --- | --- |
| Drag (not in split), scroll, middle-drag | pans |
| ⌘-scroll, pinch | zooms round the pointer |
| Double-click | fitted ↔ twice the fitted size (actual size for a small image), at the pointer |
| A click beside the image | `onBackgroundTap` |
| F, `=` `-`, `0` (with focus) | fits; steps; actual size |

It is controlled: it writes `zoom` and `split` through their bindings (`onZoomChange`,
`onSplitChange`) and shows what it is given. The same actions are public: `fitToView`, `step`,
`actualSize`, `setZoomLevel(_:anchor:)`, `pan(by:)`, `setSplit(_:)`.

## MaskPainter

```swift
MaskPainter("Mask", image: texture, strokes: self.strokes, brush: self.brush, erasing: self.erasing) { stroke in
  self.strokes.append(stroke)
}
```

AIStudio's `MaskEditorView` canvas. A stroke is a `MaskStroke`:
- `points`, from 0 to 1 across and down the image;
- `width`, a share of the image's width;
- `erase`.

**What it draws.** The image is fitted with `padding` (12) round it. The mask is drawn over it in
the destructive hue at 50%, with `base` (an earlier mask, white painted) under the strokes. Under
the pointer is a ring as wide as the brush.

**Painting.**
- A drag paints one stroke, or with `erasing` erases one, and draws it as the pointer moves.
- On release it reports the stroke to `onStroke`: one undo step.
- The app adds the stroke to `strokes` and passes them back. Passed back, the stroke is not drawn again.
- Undo and Clear are the app's: they change `strokes`, and a list that is not the drawn one plus
  more redraws the mask.
- `paint(_:)` is the same path, for automation.

**Saving.** `MaskRaster.render(strokes:base:width:height:)` makes the mask at the image's size,
white where the image is regenerated and black where it stays (AIStudio's `save`).
`MaskRaster.png(_:)` encodes it.

**How the mask is kept.** It is a grayscale bitmap on the CPU, at most 1,024 pixels on its long
side, so overlaps do not darken and the eraser takes paint away.
- A drag draws only its newest segment into it, then copies the bitmap to one of two alpha
  textures in turn: the one a frame is reading is never written.
- At 1,024 × 683 that is a 0.7 MB copy per pointer move. Idle, it costs nothing.
- `coverage`, the share painted, is a pass over the bitmap, computed on demand.

## MediaPlayer and Waveform

```swift
MediaPlayer("Result", url: url)                      // the kind from the file's type
MediaPlayer("Voice", url: url, autoplay: true, muted: false)
Waveform(peaks: peaks, progress: 0.4) { fraction in player.seek(fraction: fraction) }
```

AIStudio's `VideoResultView`, `AudioResultView` and `ChatAudioPlayer`.

**A video** is AVKit's `AVPlayerView`, with its own controls, in a `NativeView`
(`docs/NativeViews.md`). Its rules apply: the view draws over the tree, and clicks inside it are
AVKit's. `VideoFilePlayback` sends play, pause and seeks to the main thread, where the view uses
the player.

**Audio** is drawn by the element:
- the waveform (`AudioWaveform.peaks(of:buckets:)`, read once off the window's thread): a press or
  a drag seeks;
- an accent play button with the theme's play and pause icons;
- the time, "0:01.2 / 0:04.0";
- the file's name.

Under 96 points high it is one compact row on the control background: the button, the waveform
and "0:04" (the position while it plays). Space plays or pauses when it has focus. Playing at the
end starts from the beginning again.

**Cost.** While it plays it draws each frame (a frame observer), and the time is reshaped only
when its tenths change. Paused, it is idle.

**What plays.** A `MediaPlayback` is what the player drives: `AudioFilePlayback` (AVAudioPlayer),
`VideoFilePlayback` (AVPlayer), or an app's or a test's own (`init(_:playback:kind:…)`). The
player's actions are `play`, `pause`, `toggle`, `seek(to:)` and `seek(fraction:)`, and
`onStateChange` hears each start, stop and seek.

`Waveform` is the bars alone: a history row's thumbnail, or a seek bar when it has `onSeek`.
`WaveformDrawing.draw` draws them in any `Graphics2D`.

## SpectrumView

```swift
let store = SpectrumStore(rows: 160, columns: 400, seconds: 10, hertz: 25...16_000)
SpectrumView("Spectrum", store, placeholder: "Play to see the sound")
store.append(levels, marks: [.init("Firing", hertz: 120)])     // dB by row, from any thread
```

A sound's last moments: time from left to right with the newest at the right edge, frequencies
upwards in equal steps for the ear, the louder the stronger, in the first chart colour. Lines at
100, 1k and 10k Hz. A `Mark` says where something should be heard; the marks of one name make a
line with that name at its end, so one sees whether the sound follows it.

`MetalGraphicsSound`'s `SoundSpectrum` makes such columns, forty a second, from samples; any other
source of levels will do.

**Cost.** A column that comes writes a strip of one texel by `rows` into the texture and draws two
pictures and at most a hundred strokes per line; the store keeps `rows × columns` bytes. With no
new column nothing runs. The texture is a ring, with a few columns to spare, so that no column is
written that a frame on its way to the screen reads.

## Automation

Each element is found by its label through its registry (`ImageViewer.registry`,
`MaskPainter.registry`, `MediaPlayer.registry`). An app serves the commands by merging
`MediaAutomation.commands` into its own, as the Storybook does. They run on the element's thread
through the paths its input takes. Table: `docs/Automation.md` ▸ Media views.

By label:

| Element | Item | Label | Value |
| --- | --- | --- | --- |
| ImageViewer | its image (`ImageViewerImage`) | `label image` | the zoom in percent |
| ImageViewer, in split | the divider (`ImageViewerDivider`) | `label divider` | the split |
| MaskPainter | the canvas (`MaskCanvas`) | `label canvas` | the strokes' count; drag on it to paint |
| MediaPlayer (audio) | the button (`MediaPlayButton`) | `Play` or `Pause` | |
| MediaPlayer (audio) | the waveform (`Waveform`) | `label waveform` | the position as a share |
| MediaPlayer (video) | a `NativeView` | the player's label | |
| SpectrumView | itself | its label | `columns`, `loudest` in Hz, `marks` by name in Hz |

## Not yet

- No immediate counterparts (`ImmediateStorybookTests.ParityTests` exempts the five); they wait
  until an immediate app needs them.
- The viewer's split has no zoom of its own beyond the shared one.
- The painter does not zoom.
- Audio has no volume control or scrubbing preview.
- A video's controls are AVKit's, not the design system's.
