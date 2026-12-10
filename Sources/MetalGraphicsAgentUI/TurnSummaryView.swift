import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

/// The card at the end of a finished turn: what changed, what was checked, what was not, and a
/// Verify button that runs the missing checks. Built from library components, styled like a tool card.
enum TurnSummaryView {
  static let maxFiles = 8
  static let maxChips = 9

  static func countsText(_ file: AgentTurnSummary.FileChange) -> String {
    file.created ? "new · +\(file.added)" : "+\(file.added) \u{2212}\(file.removed)"
  }

  static func make(_ summary: AgentTurnSummary, turn: AgentTurn, actions: ChatTurnActions, canVerify: Bool) -> UIElement {
    let spacing = Theme.current.spacing
    func caption(_ text: String) -> UIElement { Text(text).font(.subheadline).foregroundColor(.secondaryLabel) }

    var header: [UIElement] = [Text("Turn summary").font(.headline), Spacer()]
    if summary.verifying {
      header.append(Text("Verifying…").font(.callout).foregroundColor(.secondaryLabel))
    } else if !summary.unchecked.isEmpty && canVerify {
      header.append(Button("Verify") { actions.verify(turn) }.buttonStyle(.bordered)
        .help("Run the checks this turn did not run, without Claude"))
    }

    var rows: [UIElement] = [HStack(spacing: spacing.xs) { return header }]

    if !summary.files.isEmpty || !summary.items.isEmpty {
      rows.append(caption("Changed"))
      for file in summary.files.prefix(maxFiles) {
        rows.append(HStack(spacing: spacing.xs) {
          Text(file.path).font(.callout).lineLimit(1)
          Spacer()
          Text(countsText(file)).font(.caption).foregroundColor(.secondaryLabel)
        })
      }
      if summary.files.count > maxFiles {
        rows.append(Text("and \(summary.files.count - maxFiles) more").font(.caption).foregroundColor(.tertiaryLabel))
      }
      if !summary.items.isEmpty {
        // A row of chips does not wrap: a few per row, then a count.
        let perRow = 3
        let shown = Array(summary.items.prefix(maxChips))
        for start in stride(from: 0, to: shown.count, by: perRow) {
          let chips: [UIElement] = shown[start..<min(start + perRow, shown.count)].map { ChatTurnView.chip($0, turn: turn, actions: actions).draggable($0) }
          rows.append(HStack(spacing: spacing.xs) { return chips }.clipped())
        }
        if summary.items.count > maxChips {
          rows.append(Text("and \(summary.items.count - maxChips) more").font(.caption).foregroundColor(.tertiaryLabel))
        }
      }
    }

    if !summary.checks.isEmpty {
      rows.append(caption("Checked"))
      for check in summary.checks {
        let icon: UIElement
        switch check.passed {
        case true?: icon = Image(icon: .checkmark).foregroundColor(.success)
        case false?: icon = Image(icon: .xmark).foregroundColor(.destructive)
        case nil: icon = Image(icon: .sparkle).foregroundColor(.secondaryLabel)
        }
        rows.append(HStack(spacing: spacing.xs) {
          icon
          Text(check.title).font(.callout)
          Text(check.detail).font(.callout).foregroundColor(.secondaryLabel).lineLimit(1)
        })
      }
    }

    if !summary.unchecked.isEmpty {
      rows.append(caption("Not checked"))
      for expected in summary.unchecked {
        rows.append(HStack(spacing: spacing.xs) {
          Image(icon: .ellipsis).foregroundColor(.warning)
          Text(expected.title).font(.callout)
          Text(expected.reason).font(.callout).foregroundColor(.secondaryLabel).lineLimit(1)
        })
      }
    }

    let shape = UIShape.rect(cornerRadius: ToolCallCardMetrics.radius)
    return VStack(alignment: .leading, spacing: spacing.xs) { return rows }
      .padding(Inset(vertical: spacing.sm, horizontal: spacing.sm))
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(ToolCallCardMetrics.fill, in: shape)
      .border(ToolCallCardMetrics.borderColor, width: ToolCallCardMetrics.borderWidth, in: shape)
  }
}
