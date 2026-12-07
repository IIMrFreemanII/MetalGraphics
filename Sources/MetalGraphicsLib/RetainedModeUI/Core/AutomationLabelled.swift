/// Something that names itself to automation (the MCP bridge's `inspect` and `act` labels) when
/// its own text does not: a dock tab by its title, a text editor by its `label`.
package protocol AutomationLabelled: AnyObject {
  var automationLabel: String? { get }
}
