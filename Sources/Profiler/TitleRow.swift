import AppKit
import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import ProfilerModel
import UniformTypeIdentifiers

/// The native open and save panels, through the automation layer so a driven app can answer them.
enum ProfilerFiles {
  static let traceType = UTType(filenameExtension: "mgtrace") ?? .data

  @MainActor static func open(baseline: Bool = false) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [Self.traceType, .data]
    panel.allowsMultipleSelection = false
    guard let url = AutomationFileDialogs.runModal(panel)?.first else { return }
    let session = ProfilerSession.shared
    do {
      if baseline { try session.openBaseline(url) } else { try session.open(url) }
      session.setNotice(nil)
    } catch {
      session.setNotice("Could not open \(url.lastPathComponent): \(error)")
    }
  }

  @MainActor static func save() {
    let session = ProfilerSession.shared
    let panel = NSSavePanel()
    panel.allowedContentTypes = [Self.traceType]
    panel.nameFieldStringValue = session.captureName.hasSuffix(".mgtrace") ? session.captureName : session.captureName + ".mgtrace"
    guard let url = AutomationFileDialogs.runModal(panel) else { return }
    do {
      try session.save(to: url)
      session.setNotice(nil)
    } catch {
      session.setNotice("Could not save \(url.lastPathComponent): \(error)")
    }
  }
}

/// A button with a face of its own that opens a menu of items when pressed: `Menu`, whose face is
/// fixed to a bordered pop-up. The items are made afresh each time it opens.
final class ChipMenu: SingleChildElement {
  init(items: @escaping () -> [UIElement], @UIElementBuilder label: () -> [UIElement]) {
    let button = Button(label: label).buttonStyle(.plain)
    let menu = button.contextMenu(items)
    super.init()
    self.child = menu
    button.action = { [unowned menu] in menu.open() }
  }
}

/// The 52 pt row over the window: the target chip and its menu, Record or Stop with the elapsed
/// time, Live or Paused, Compare and Save. Its empty parts drag the window.
final class TitleRow: SessionObserver {
  static let height: Float = 52
  private static let hairline: Float = 0.5

  private let badge = KindBadge("–", color: .hue(.gray))
  private let nameText = Text("No target").font(.headline).lineLimit(1)
  private let detailText = Text("Not attached").font(.footnote).foregroundColor(.secondaryLabel).lineLimit(1)
  private let recordButton: Button
  private let recordText: Text
  private var recordShown: Bool?
  private let elapsedText = Text("").font(.system(size: 12, design: .monospaced)).foregroundColor(.destructive)
  private let followPicker: Picker
  private let compareButton: Button
  private let saveButton: Button
  private var leftProbe: TitleProbe!
  private var middleProbe: TitleProbe!
  private var rightProbe: TitleProbe!
  private var size = SIMD2<Float>.zero

  override init() {
    let session = ProfilerSession.shared
    let recordText = Text("Record")
    self.recordText = recordText
    recordButton = Button(
      action: {
        if session.isRecording {
          inBackground { try session.stop() }
        } else if session.target != nil {
          inBackground { try session.record(sampler: session.launchSampler) }
        } else {
          session.setAttachSheet(true)
        }
      },
      label: {
        Self.recordMark(recording: false)
        recordText
      }
    ).buttonStyle(.bordered)
    followPicker = Picker(
      "Follow", selection: "Live",
      onSelectionChange: Picker.adapt { (value: String) in session.setFollow(value == "Live") }
    ) {
      Text("Live").tag("Live")
      Text("Paused").tag("Paused")
    }.pickerStyle(.segmented)
    compareButton = Button("Compare…") {
      if session.baseline != nil { session.setTab(.compare) } else { onMain { ProfilerFiles.open(baseline: true) } }
    }
    saveButton = Button("Save…") { onMain { ProfilerFiles.save() } }
    super.init()
    let chip = ChipMenu(items: { Self.menuItems() }) {
      badge
      VStack(alignment: .leading, spacing: 0) {
        nameText
        detailText
      }
      Image(icon: .chevronDown).foregroundColor(.secondaryLabel)
    }.help("Target")
    leftProbe = TitleProbe(chip, clearsTrafficLights: true)
    middleProbe = TitleProbe(HStack(spacing: 12) {
      recordButton
      followPicker.frame(width: 250)
    })
    rightProbe = TitleProbe(HStack(spacing: 8) {
      compareButton
      saveButton
    })
    let row = HStack(spacing: 0) {
      leftProbe
      Spacer()
      middleProbe
      Spacer()
      rightProbe
    }
    .padding(Inset(horizontal: 12))
    self.child = VStack(spacing: 0) {
      row.frame(maxWidth: .infinity).frame(height: Self.height - Self.hairline)
      Rectangle(.separator).frame(height: Self.hairline)
    }.background(.barTint)
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.sessionDidChange(context)
  }

  override func sessionDidChange(_ context: UIContext) {
    let s = ProfilerSession.shared
    let (target, status, recording, follow, hasFrames, seconds) = s.withLock {
      (s.target, s.status, s.isRecording, s.follow, !s.capture.frames.isEmpty, Int(s.elapsedSeconds))
    }
    if let target {
      badge.setLetter(String(target.app.prefix(1)), context)
      badge.setColor(KindBadge.color(forLetter: String(target.app.prefix(1))), context)
      nameText.setText(target.app, context)
      detailText.setText("pid \(target.pid) · \(target.configuration)", context)
    } else {
      let name = s.withLock { s.captureName }
      badge.setLetter(hasFrames ? String(name.prefix(1)) : "–", context)
      badge.setColor(.hue(.gray), context)
      nameText.setText(hasFrames ? name : "No target", context)
      detailText.setText(status == .idle ? (hasFrames ? "Capture" : "Not attached") : status.text, context)
    }
    recordText.setText(recording ? "Stop" : "Record", context)
    elapsedText.setText("\(seconds) s", context)
    if recordShown != recording {
      recordShown = recording
      let mark = Self.recordMark(recording: recording)
      recordButton.replaceChildren(recording ? [mark, recordText, elapsedText] : [mark, recordText], context)
    }
    followPicker.setSelection(follow ? "Live" : "Paused", context)
    saveButton.setDisabled(!hasFrames, context)
  }

  /// The board's mark: a 9 pt dot in the destructive colour to record, a square in the label colour to stop.
  private static func recordMark(recording: Bool) -> UIElement {
    Rectangle(.clear).frame(width: 9, height: 9)
      .background(recording ? .label : .destructive, in: UIShape.rect(cornerRadius: recording ? 1.5 : 4.5))
  }

  // MARK: Menu

  private static func menuItems() -> [UIElement] {
    let s = ProfilerSession.shared
    var items: [UIElement] = []
    let current = s.target
    let found = s.targets()
    if found.isEmpty {
      items.append(MenuItem("No running targets", disabled: true))
    }
    for target in found {
      items.append(MenuItem("\(target.app) · pid \(target.pid)", checked: target == current) {
        inBackground { try s.attach(target) }
      })
    }
    items.append(MenuSeparator())
    items.append(MenuItem("Attach…") { s.setAttachSheet(true) })
    items.append(MenuItem("Launch…") { s.setAttachSheet(true) })
    items.append(MenuSeparator())
    items.append(MenuItem("Open Capture…") { onMain { ProfilerFiles.open() } })
    items.append(MenuItem("Save Capture…") { onMain { ProfilerFiles.save() } })
    items.append(MenuItem("Open Baseline…") { onMain { ProfilerFiles.open(baseline: true) } })
    return items
  }

  // MARK: Drag regions

  override func calcSize(_ proposal: ProposedSize) -> SIMD2<Float> {
    self.size = super.calcSize(proposal)
    return self.size
  }

  override func calcPosition(_ position: SIMD2<Float>) {
    super.calcPosition(position)
    guard TitleBarInsets.current.top > 0 else { return }
    let end = position.x + self.size.x
    let gaps: [(Float, Float)] = [
      (position.x, leftProbe.origin.x),
      (leftProbe.origin.x + leftProbe.extent.x, middleProbe.origin.x),
      (middleProbe.origin.x + middleProbe.extent.x, rightProbe.origin.x),
      (rightProbe.origin.x + rightProbe.extent.x, end),
    ]
    for (from, to) in gaps {
      TitleBarInsets.addDragRegion(float4(from, position.y, max(to - from, 0), self.size.y))
    }
  }
}
