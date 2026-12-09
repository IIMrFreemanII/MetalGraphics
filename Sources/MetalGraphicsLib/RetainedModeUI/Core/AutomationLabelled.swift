/// Something that names itself to automation (the MCP bridge's `inspect` and `act` labels) when
/// its own text does not: a dock tab by its title, a text editor by its `label`.
package protocol AutomationLabelled: AnyObject {
  var automationLabel: String? { get }
}

/// Something with a selected state automation reports (`inspect`'s and `changes`' `selected`):
/// a picker's segment, a list row.
package protocol AutomationSelectable: AnyObject {
  var automationSelected: Bool { get }
}

/// The root of a dock panel's content: automation's app graph says which panel an element is
/// in by the nearest one above it.
package protocol AutomationPanelScoped: AnyObject {
  var automationPanelID: String { get }
}
