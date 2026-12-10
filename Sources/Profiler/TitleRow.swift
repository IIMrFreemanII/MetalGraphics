import AppKit
import Foundation
import MetalGraphicsAutomation
import MetalGraphicsLib
import ProfilerModel
import UniformTypeIdentifiers

/// The native open and save panels, through the automation layer so a driven app can answer them.
enum ProfilerFiles {
  static let traceType = UTType(filenameExtension: "mgtrace") ?? .data

  /// What shows the panels and a file in the Finder: a test answers them in its place. The
  /// panels are not modal (`begin`, not `runModal`), so the app keeps answering automation while
  /// one is up, and `native` can accept or cancel it.
  @MainActor static var chooseToOpen: (NSOpenPanel, @escaping @MainActor (URL?) -> Void) -> Void = { panel, done in
    AutomationFileDialogs.begin(panel) { done($0?.first) }
  }
  @MainActor static var chooseToSave: (NSSavePanel, @escaping @MainActor (URL?) -> Void) -> Void = { panel, done in
    AutomationFileDialogs.begin(panel) { done($0) }
  }
  @MainActor static var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

  @MainActor static func open(baseline: Bool = false) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [Self.traceType, .data]
    panel.allowsMultipleSelection = false
    self.chooseToOpen(panel) { url in
      if let url { self.open(url, baseline: baseline) }
    }
  }

  /// Opens the file the panel chose, as the capture or the baseline; a failure is the notice.
  @MainActor static func open(_ url: URL, baseline: Bool = false) {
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
    self.chooseToSave(panel) { url in
      if let url { self.save(to: url) }
    }
  }

  /// Saves the capture where the panel chose; a failure is the notice.
  @MainActor static func save(to url: URL) {
    let session = ProfilerSession.shared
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

/// The 52 pt row over the window, sharing the title bar (the Profiler board's Header): the
/// target chip with its menu and a state line, then Record or Stop (with the elapsed time), the
/// Follow chip and the status group (a sparkline of frame times and the numbers, which opens the
/// details popover), and on the right Compare with Baseline and Save Capture. Parts drop as the
/// window narrows; its empty parts drag the window.
final class TitleRow: SessionObserver {
  static let height: Float = 52
  private static let hairline: Float = 0.5
  /// The icon buttons' square, and their glyphs'.
  static let iconButton: Float = 28
  static let sparkSize = SIMD2<Float>(64, 20)

  /// What a window this wide shows: everything; no sparkline; no second lines either; and
  /// shorter numbers.
  enum Width: Int, Comparable {
    case tiny, narrow, medium, wide

    init(_ width: Float) {
      self = width >= 900 ? .wide : width >= 800 ? .medium : width >= 680 ? .narrow : .tiny
    }

    static func < (a: Width, b: Width) -> Bool { a.rawValue < b.rawValue }
  }

  private let badge = KindBadge("–", color: .hue(.gray))
  private let nameText = Text("No target").font(.headline).lineLimit(1)
  private let stateDot: Background
  private let detailText: Text
  private let detailGate: Gate
  private let recordButton: Button
  private let recordText: Text
  private var recordShown: Bool?
  private let elapsedText = Text("").font(.system(size: 12, design: .monospaced)).foregroundColor(.destructive)
  private var elapsedShown = -1
  private let followChip: ToggleChip
  private let statusButton: Button
  private let statusGate: Gate
  private let details: PresentationElement
  private let sparkSeries: ChartSeriesStore
  private let sparkGate: Gate
  private let meanText: Text
  private let restText: Text
  private let secondText: Text
  private let droppedText: Text
  private let secondGate: Gate
  private var statsShown: HeaderStats?
  private var shortShown: Bool?
  private let compareButton: Button
  private let saveButton: Button
  private var leftProbe: TitleProbe!
  private var middleProbe: TitleProbe!
  private var rightProbe: TitleProbe!
  private var size = SIMD2<Float>.zero
  private(set) var width: Width?

  override init() {
    let session = ProfilerSession.shared
    let mono12 = TextFont.system(size: 12, design: .monospaced), mono10 = TextFont.system(size: 10, design: .monospaced)
    let meanText = Text("").font(mono12).lineLimit(1)
    let restText = Text("").font(mono12).foregroundColor(.label).lineLimit(1)
    let secondText = Text("").font(mono10).foregroundColor(.secondaryLabel).lineLimit(1)
    let droppedText = Text("").font(mono10).foregroundColor(.warning).lineLimit(1)
    let detailText = Text("Not attached").font(.footnote).foregroundColor(.secondaryLabel).lineLimit(1)
    let sparkSeries = ChartSeriesStore(name: "Frame time")
    (self.meanText, self.restText, self.secondText, self.droppedText, self.detailText, self.sparkSeries) =
      (meanText, restText, secondText, droppedText, detailText, sparkSeries)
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
    followChip = ToggleChip("Follow", isOn: false, onIsOnChange: { session.setFollow($0) }).disabled(true)
    // The status group: the sparkline, then the numbers over the frames, the dropped count after.
    var config = ChartConfig()
    config.showsXAxis = false
    config.showsYAxis = false
    config.showsGrid = false
    config.interactions = .none
    config.padding = 1
    config.animationDuration = 0
    let plot = ChartPlot(content: [
      AreaMark(sparkSeries).foregroundStyle(.chart(0)).gradient().opacity(0.3),
      LineMark(sparkSeries).foregroundStyle(.chart(0)).lineWidth(1.2),
      RuleMark(y: HeaderStats.budgetMs).foregroundStyle(.separator),
    ], config: config)
    plot.title = "Frame time"
    let sparkGate = Gate(plot.frame(width: Self.sparkSize.x, height: Self.sparkSize.y).padding(Inset(left: 0, top: 0, right: 10, bottom: 0)))
    let secondGate = Gate(HStack(spacing: 0) {
      secondText
      droppedText
    })
    self.sparkGate = sparkGate
    self.secondGate = secondGate
    statusButton = Button(action: { session.setStatusDetailsOpen(!session.statusDetailsOpen) }) {
      sparkGate
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 0) {
          meanText
          restText
        }
        secondGate
      }
    }.buttonStyle(.borderless)
    let details = statusButton.help("Status").popover(isPresented: false)
    details.content = { [StatusPopover()] }
    details.onIsPresentedChange = { session.setStatusDetailsOpen($0) }
    self.details = details
    // Named "Status" for automation: its own texts are the numbers, which change.
    statusGate = Gate(Labelled("Status", details).padding(Inset(left: 10, top: 0, right: 0, bottom: 0)))
    compareButton = Button(action: {
      if session.baseline != nil { session.setTab(.compare) } else { onMain { ProfilerFiles.open(baseline: true) } }
    }) { Self.icon(.compare) }.buttonStyle(.borderless)
    saveButton = Button(action: { onMain { ProfilerFiles.save() } }) { Self.icon(.save) }.buttonStyle(.borderless)
    let stateDot = Rectangle(.clear).frame(width: 6, height: 6).background(.tertiaryLabel, in: UIShape.rect(cornerRadius: 3))
    self.stateDot = stateDot
    detailGate = Gate(HStack(spacing: 5) {
      stateDot
      detailText
    })
    super.init()
    // Labelled: the chip shows the target's name, so its `.help` alone would not name it.
    let chip = Labelled("Target", ChipMenu(items: { Self.menuItems() }) {
      badge
      VStack(alignment: .leading, spacing: 1) {
        nameText
        detailGate
      }
      Image(icon: .chevronDown).foregroundColor(.secondaryLabel)
    }.help("Target"))
    leftProbe = TitleProbe(chip, clearsTrafficLights: true)
    middleProbe = TitleProbe(HStack(spacing: 10) {
      recordButton
      followChip
      statusGate
    })
    rightProbe = TitleProbe(HStack(spacing: 4) {
      compareButton.help("Compare with Baseline…")
      saveButton.help("Save Capture…")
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

  /// A 16 pt glyph in the label colour, padded so the borderless hover fill is the board's 28 pt
  /// square.
  private static func icon(_ icon: ThemeIcon) -> UIElement {
    let outset = SIMD2<Float>(6, 3)
    return Image(icon: icon).foregroundColor(.label)
      .frame(width: iconButton - 2 * outset.x, height: iconButton - 2 * outset.y)
  }

  override func mount(_ context: UIContext) {
    super.mount(context)
    self.sessionDidChange(context)
  }

  override func sessionDidChange(_ context: UIContext) {
    let s = ProfilerSession.shared
    let v = s.withLock {
      (target: s.target, status: s.status, recording: s.isRecording, follow: s.follow, frames: s.capture.frames.count,
       seconds: Int(s.elapsedSeconds), notice: s.notice, name: s.captureName, app: s.capture.app,
       config: s.target?.configuration ?? s.capture.sessions.last?.configuration, detailsOpen: s.statusDetailsOpen)
    }
    // The chip: what is profiled, and in what state.
    let dotColor: float4
    switch v.status {
    case .recording: dotColor = .destructive
    case .attached: dotColor = .success
    case .reconnecting, .failed, .launching: dotColor = .warning
    case .idle: dotColor = .tertiaryLabel
    }
    if let target = v.target {
      let letter = String(target.app.prefix(1))
      badge.setLetter(letter, context)
      badge.setColor(KindBadge.color(forLetter: letter), context)
      nameText.setText(target.app, context)
      detailText.setText("\(v.status.text) · pid \(target.pid) · \(target.configuration)", context)
    } else {
      let hasFrames = v.frames > 0
      badge.setLetter(hasFrames ? String(v.name.prefix(1)) : "–", context)
      badge.setColor(.hue(.gray), context)
      nameText.setText(hasFrames ? v.name : "No target", context)
      let capture = ["Capture", v.app, v.config].compactMap { $0 }.joined(separator: " · ")
      detailText.setText(v.status == .idle ? (hasFrames ? capture : "Not attached") : v.status.text, context)
    }
    if let notice = v.notice {
      detailText.setText("▲ " + notice, context)
      detailText.setForegroundColor(.warning, context)
      stateDot.setColor(.warning, context)
    } else {
      detailText.setForegroundColor(.secondaryLabel, context)
      stateDot.setColor(dotColor, context)
    }
    // Record or Stop, the elapsed time inside Stop.
    recordText.setText(v.recording ? "Stop" : "Record", context)
    if v.recording, v.seconds != elapsedShown {
      elapsedShown = v.seconds
      elapsedText.setText(HeaderStats.clock(Double(v.seconds)), context)
    }
    if recordShown != v.recording {
      recordShown = v.recording
      let mark = Self.recordMark(recording: v.recording)
      recordButton.replaceChildren(v.recording ? [mark, recordText, elapsedText] : [mark, recordText], context)
    }
    // On only while recording: a disabled chip draws plain, as the board's.
    followChip.setIsOn(v.follow && v.recording, context)
    followChip.setDisabled(!v.recording, context)
    saveButton.setDisabled(v.frames == 0, context)
    self.showStats(s.headerStats(), context)
    details.setIsPresented(v.detailsOpen && v.frames > 0, context)
  }

  /// The numbers, when they changed: at most four times a second while recording.
  private func showStats(_ stats: HeaderStats?, _ context: UIContext) {
    let short = (self.width ?? .wide) < .narrow
    guard stats != statsShown || short != shortShown else { return }
    statsShown = stats
    shortShown = short
    statusGate.setOpen(stats != nil, context)
    guard let stats else { return }
    let live = stats.source == .live
    meanText.setText(stats.meanText, context)
    meanText.setForegroundColor(!live || stats.isIdle ? .secondaryLabel : stats.meanMs < HeaderStats.fastMs ? .label : stats.meanMs < HeaderStats.budgetMs ? .warning : .destructive, context)
    restText.setText(stats.restText(short: short), context)
    restText.setForegroundColor(live && !stats.isIdle ? .label : .secondaryLabel, context)
    secondText.setText(stats.secondText, context)
    droppedText.setText(stats.droppedText, context)
    sparkSeries.replace(xs: stats.spark.indices.map(Double.init), ys: stats.spark)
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

  // MARK: Width and drag regions

  override func calcSize(_ proposal: ProposedSize) -> SIMD2<Float> {
    let width = Width(proposal.width ?? .infinity)
    if width != self.width, let context {
      // Parts dropped or shown, as the window crosses a threshold. The gates mark themselves and
      // their containers; what was measured above in this pass, with the old parts, is measured
      // again.
      self.width = width
      sparkGate.setOpen(width >= .wide, context)
      secondGate.setOpen(width >= .medium, context)
      detailGate.setOpen(width >= .medium, context)
      self.showStats(statsShown, context)
      context.discardMeasurementsOfThisPass()
    }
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

/// Its content under a fixed name for automation (`act label:`), for a control whose own texts
/// change, as the header's numbers do.
final class Labelled: SingleChildElement, AutomationLabelled {
  let automationLabel: String?

  init(_ label: String, _ content: UIElement) {
    self.automationLabel = label
    super.init()
    self.child = content
  }
}

/// Its content, or nothing when closed: no size, not drawn, not hit. The parts a narrow title
/// row drops.
final class Gate: SingleChildElement {
  private(set) var isOpen = true

  init(_ content: UIElement) {
    super.init()
    self.child = content
  }

  func setOpen(_ open: Bool, _ context: UIContext) {
    guard open != self.isOpen else { return }
    self.isOpen = open
    self.setHidden(!open, context)
    context.invalidateLayout(of: self)
  }

  override func getSize() -> SIMD2<Float> { self.isOpen ? super.getSize() : .zero }
  override func sizeThatFits(_ proposal: ProposedSize) -> SIMD2<Float> { self.isOpen ? super.sizeThatFits(proposal) : .zero }
  override func calcSize(_ proposal: ProposedSize) -> SIMD2<Float> { self.isOpen ? super.calcSize(proposal) : .zero }

  override func calcPosition(_ position: SIMD2<Float>) {
    if self.isOpen { super.calcPosition(position) }
  }
}

/// The header's details popover: the state, then the target, the connection, the frame times and
/// the capture, as `ProfilerSession.statusDetails` lists them.
final class StatusPopover: SingleChildElement {
  static let width: Float = 360
  static let keyWidth: Float = 96

  override init() {
    let d = ProfilerSession.shared.statusDetails()
    super.init()
    var rows: [UIElement] = []
    let dot: float4 = switch d.stateName {
    case "recording": .destructive
    case "attached": .success
    case "reconnecting", "failed", "launching": .warning
    default: .tertiaryLabel
    }
    rows.append(HStack(spacing: 6) {
      Rectangle(.clear).frame(width: 6, height: 6).background(d.notice != nil ? .warning : dot, in: UIShape.rect(cornerRadius: 3))
      Text(d.state).font(.headline)
      if let elapsed = d.elapsed { Text(elapsed).font(.system(size: 12, design: .monospaced)).foregroundColor(.secondaryLabel) }
    }.padding(Inset(left: 14, top: 0, right: 14, bottom: 4)))
    if let notice = d.notice {
      rows.append(Text("▲ " + notice).font(.footnote).foregroundColor(.warning).lineLimit(3)
        .padding(Inset(left: 14, top: 0, right: 14, bottom: 4)))
    }
    for section in d.sections {
      rows.append(Text(section.title).font(.subheadline).foregroundColor(.secondaryLabel)
        .padding(Inset(left: 14, top: 8, right: 14, bottom: 2)))
      for row in section.rows {
        rows.append(HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(row.title).font(.footnote).foregroundColor(.secondaryLabel).frame(width: Self.keyWidth, alignment: .leading)
          Text(row.value).font(.system(size: 11, design: .monospaced)).foregroundColor(row.warns ? .warning : .label).lineLimit(1)
          Spacer()
        }.padding(Inset(vertical: 2, horizontal: 14)))
      }
    }
    let url = d.captureURL
    let reveal = Button("Reveal in Finder") {
      if let url { onMain { ProfilerFiles.reveal(url) } }
    }.buttonStyle(.borderless).disabled(url == nil)
    rows.append(HStack(spacing: 8) {
      Button("Save Capture…") { onMain { ProfilerFiles.save() } }.buttonStyle(.bordered)
      reveal
    }.padding(Inset(left: 14, top: 8, right: 14, bottom: 0)))
    self.child = VStack(alignment: .leading, spacing: 0, content: elements(rows))
      .padding(Inset(vertical: 10, horizontal: 0))
      .frame(width: Self.width, alignment: .leading)
  }
}
