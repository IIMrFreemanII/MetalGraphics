import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

/// What the report card of a sweep can do. Called on the window's thread; the panel hops to the main actor.
struct SweepActions {
  var fix: (AgentSweepFinding) -> Void = { _ in }
  var pause: () -> Void = {}
  var resume: () -> Void = {}
  var cancel: () -> Void = {}
  var openReport: () -> Void = {}
  var display: (AgentReference) -> AgentChipDisplay = { AgentChipDisplay(letter: "?", hue: .gray, label: $0.id) }
  var open: (AgentReference) -> Void = { _ in }
  var hover: (AgentReference?) -> Void = { _ in }
}

/// The card at the top of a sweep chat: the run's state and progress, its findings by severity (each with
/// Fix with Claude), and Pause, Resume, Cancel or Open Report. Styled like the turn summary card.
enum SweepReportView {
  /// The card sits above the transcript: a few rows, then a count; the report file and agent.sweep.status have them all.
  static let maxRows = 8
  static let order: [(severity: AgentSweepFinding.Severity, title: String)] = [
    (.error, "Errors"), (.warning, "Warnings"), (.needsCheck, "Needs check"), (.info, "Info"),
  ]

  static func progress(_ run: AgentSweepRun) -> String {
    var text = "\(run.done) of \(run.items.count) items · \(run.turns) turns · $" + String(format: "%.2f", run.spentUSD)
    if let budget = run.budgetUSD { text += " · budget $" + String(format: "%.2f", budget) }
    if let failure = run.failure { text += " · \(failure)" }
    return text
  }

  static func make(_ run: AgentSweepRun, actions: SweepActions) -> UIElement {
    let spacing = Theme.current.spacing
    func caption(_ text: String) -> UIElement { Text(text).font(.subheadline).foregroundColor(.secondaryLabel) }

    var header: [UIElement] = [Text("Sweep: \(run.title)").font(.headline), Spacer()]
    switch run.state {
    case .running:
      header.append(Button("Pause") { actions.pause() }.buttonStyle(.bordered))
      header.append(Button("Cancel") { actions.cancel() }.buttonStyle(.bordered))
    case .paused:
      header.append(Button("Resume") { actions.resume() }.buttonStyle(.bordered))
      header.append(Button("Cancel") { actions.cancel() }.buttonStyle(.bordered))
    case .finished, .cancelled, .failed:
      if run.reportPath != nil { header.append(Button("Open Report") { actions.openReport() }.buttonStyle(.bordered)) }
    }

    var rows: [UIElement] = [HStack(spacing: spacing.xs) { return header }]
    rows.append(Text(progress(run)).font(.callout).foregroundColor(.secondaryLabel).lineLimit(nil))

    if run.findings.isEmpty {
      rows.append(Text(run.state == .running || run.state == .paused ? "No findings yet" : "No findings").font(.callout).foregroundColor(.secondaryLabel))
    } else {
      var shown = 0
      for (severity, title) in order {
        let found = run.findings.filter { $0.severity == severity }
        guard !found.isEmpty else { continue }
        rows.append(caption("\(title) (\(found.count))"))
        for finding in found {
          guard shown < maxRows else { break }
          shown += 1
          rows.append(row(finding, actions: actions))
        }
      }
      if run.findings.count > shown {
        rows.append(Text("and \(run.findings.count - shown) more in the report").font(.caption).foregroundColor(.tertiaryLabel))
      }
    }

    let shape = UIShape.rect(cornerRadius: ToolCallCardMetrics.radius)
    return VStack(alignment: .leading, spacing: spacing.xs) { return rows }
      .padding(Inset(vertical: spacing.sm, horizontal: spacing.sm))
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(ToolCallCardMetrics.fill, in: shape)
      .border(ToolCallCardMetrics.borderColor, width: ToolCallCardMetrics.borderWidth, in: shape)
  }

  private static func icon(_ severity: AgentSweepFinding.Severity) -> UIElement {
    switch severity {
    case .error: Image(icon: .xmark).foregroundColor(.destructive)
    case .warning: Image(icon: .ellipsis).foregroundColor(.warning)
    case .needsCheck: Image(icon: .sparkle).foregroundColor(.secondaryLabel)
    case .info: Image(icon: .checkmark).foregroundColor(.secondaryLabel)
    }
  }

  private static func row(_ finding: AgentSweepFinding, actions: SweepActions) -> UIElement {
    let display = actions.display(finding.item)
    let chip = ReferenceChip(letter: display.letter, hue: display.hue, label: display.label, state: chipState(display.state))
    chip.onTap = { actions.open(finding.item) }
    chip.onHoverChange = { hovering in actions.hover(hovering ? finding.item : nil) }
    let spacing = Theme.current.spacing
    return HStack(spacing: spacing.xs) {
      icon(finding.severity)
      chip
      Text(finding.note).font(.callout).lineLimit(2)
      Spacer()
      Button("Fix with Claude") { actions.fix(finding) }.buttonStyle(.borderless)
    }
  }

  private static func chipState(_ state: AgentChipState) -> ReferenceChipState {
    switch state {
    case .normal: .normal
    case .renamed(let previous): .renamed(previous: previous)
    case .deleted(let note, _): .deleted(note: note)
    }
  }
}
