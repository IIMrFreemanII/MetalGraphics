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

/// Narrows the matches of one label to the one beside another: the "Delete" in the row whose
/// title is "Milk" (`within: "Milk"`, `tap("Delete", in: "Milk")`), where every row has a
/// "Delete" of its own.
package enum AutomationScope {
  /// The matches that share a container with one of `anchors`, a container that holds no other
  /// match: the smallest box around a row's title and its button holds that row's button only,
  /// while the list around every row holds them all. A match nested in another (a button and
  /// the text inside it) is the same thing, not another match. An anchor may be the container
  /// itself, as a `ListRow` named "Milk" is around its own button.
  package static func beside(_ anchors: [UIElement], _ matches: [UIElement]) -> [UIElement] {
    guard !anchors.isEmpty else { return [] }
    func chain(_ element: UIElement) -> [ObjectIdentifier] {
      var result: [ObjectIdentifier] = [ObjectIdentifier(element)]
      var current = element.parent
      while let e = current { result.append(ObjectIdentifier(e)); current = e.parent }
      return result
    }
    let matchChains = matches.map { (ObjectIdentifier($0), Set(chain($0))) }
    // Every element around an anchor, the anchor itself included.
    var aroundAnchors = Set<ObjectIdentifier>()
    for anchor in anchors { aroundAnchors.formUnion(chain(anchor)) }
    return matches.filter { match in
      let mine = ObjectIdentifier(match)
      let myChain = chain(match)
      let related = Set(myChain)
      // The nearest container of the match (or the match itself) that is around an anchor.
      guard let box = myChain.first(where: { aroundAnchors.contains($0) }) else { return false }
      // No other match, one that is neither inside this one nor around it, is in that box.
      return !matchChains.contains { other, otherChain in
        other != mine && !related.contains(other) && !otherChain.contains(mine) && otherChain.contains(box)
      }
    }
  }
}
