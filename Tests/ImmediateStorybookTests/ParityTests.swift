import Foundation
@testable import ImmediateStorybook
@testable import ImmediateUI
@testable import Storybook
import XCTest

/// The immediate Storybook shows what the retained one shows: the same components, in the same
/// groups, with the same stories in the same order. The retained catalog is read from the
/// `Storybook` module (types qualified, both modules being imported).
final class ParityTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// Retained components with no immediate story, and why.
  private static let exempt: Set<String> = [
    // The Renderer's editor chrome, added to the retained library first; immediate counterparts
    // wait until an immediate app needs them.
    "PaneHeader", "EditableListRow", "MenuSections", "TreeRow", "TimelineRuler",
    // Also for the Renderer: an interactive ColorWell (a second story of the same component would
    // break the stories' parity with the immediate ColorWell, which has no control form yet) and
    // a node-graph card with its drawing, which an immediate graph editor would write for itself.
    "ColorWellControl", "NodeCard",
    // AIStudio's graph editor on the retained UI: the canvas of those cards, panned, zoomed and
    // wired; an immediate graph editor would draw and hit-test its own.
    "NodeGraph",
    // AIStudio's viewers on the retained UI (zoom and compare, the mask painter, the media
    // player and its waveform); immediate counterparts wait until an immediate app needs them.
    "ImageViewer", "MaskPainter", "MediaPlayer", "Waveform",
    // The Renderer's picture of what is heard; it draws itself in any `Graphics2D` that has its texture.
    "SpectrumView",
  ]
  /// Retained groups the immediate app does not have: the retained Storybook's own showcase of
  /// the immediate UI, and Media, whose components are all exempt above.
  private static let skippedGroups: Set<String> = ["Immediate", "Media"]

  private struct Retained {
    var group: String
    var name: String
    var web: String?
    var source: String
    var args: [String]
    var stories: [(name: String, args: [String])]
  }

  private func retained() -> [Retained] {
    Storybook.StoryRegistry.catalog().components.compactMap { component in
      guard !Self.skippedGroups.contains(component.group.rawValue), !Self.exempt.contains(component.name) else { return nil }
      return Retained(
        group: component.group.rawValue, name: component.name, web: component.webName, source: component.source,
        args: component.argTypes.map(\.name),
        stories: component.stories.map { ($0.name, Array($0.args.keys)) })
    }
  }

  private static func string(_ text: ImText) -> String {
    guard let pointer = text.pointer else { return "" }
    return String(decoding: UnsafeBufferPointer(start: pointer, count: Int(text.length)), as: UTF8.self)
  }

  func testTheSameComponentsInTheSameGroups() {
    let catalog = ImmediateStorybook.Catalog.shared
    var immediate: [String: String] = [:]
    for (i, record) in catalog.components.enumerated() {
      immediate[catalog.componentNames[i]] = Self.string(record.group.title)
    }
    XCTAssertEqual(immediate.count, catalog.components.count, "component names are unique")
    let retained = self.retained()
    XCTAssertGreaterThan(retained.count, 50)
    for component in retained {
      XCTAssertEqual(immediate[component.name], component.group, "\(component.name): group")
    }
    let extra = Set(immediate.keys).subtracting(retained.map(\.name))
    XCTAssertEqual(extra, [], "components the retained Storybook does not have")
  }

  func testTheSameStoriesInTheSameOrder() {
    let catalog = ImmediateStorybook.Catalog.shared
    var immediate: [String: [String]] = [:]
    for (i, record) in catalog.components.enumerated() {
      immediate[catalog.componentNames[i]] = record.stories.range.map { catalog.storyNames[$0] }
    }
    for component in self.retained() {
      XCTAssertEqual(immediate[component.name], component.stories.map(\.name), "\(component.name): stories")
    }
  }

  func testGroupsKeepTheRetainedOrder() {
    let catalog = ImmediateStorybook.Catalog.shared
    let groups = catalog.components.map { Self.string($0.group.title) }
    var order: [String] = []
    for group in groups where order.last != group { order.append(group) }
    XCTAssertEqual(order.count, Set(order).count, "a group's components are together")
    let expected = Storybook.StoryGroup.allCases.map(\.rawValue).filter { !Self.skippedGroups.contains($0) }
    XCTAssertEqual(order, expected)
  }

  func testEverySourceFileExists() {
    let catalog = ImmediateStorybook.Catalog.shared
    for (i, record) in catalog.components.enumerated() {
      let source = Self.string(record.source)
      XCTAssertFalse(source.isEmpty, catalog.componentNames[i])
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(source).path),
        "\(catalog.componentNames[i]): \(source)")
    }
  }

  func testEveryStoryOverridesAnArgOfItsComponent() {
    let catalog = ImmediateStorybook.Catalog.shared
    for (c, record) in catalog.components.enumerated() {
      let own = Set(record.args.range)
      for s in record.stories.range {
        for o in catalog.stories[s].overrides.range {
          XCTAssertTrue(own.contains(Int(catalog.overrides[o].arg)), "\(catalog.componentNames[c]) / \(catalog.storyNames[s])")
        }
      }
      let names = record.args.range.map { catalog.argNames[$0] }
      XCTAssertEqual(names.count, Set(names).count, "\(catalog.componentNames[c]): arg names are unique")
    }
  }

  /// The args are the retained component's (names and order), so a story set on one shows on the
  /// other and `storybook.setArg` takes the same names.
  func testArgsAreTheRetainedOnes() {
    let catalog = ImmediateStorybook.Catalog.shared
    var immediate: [String: [String]] = [:]
    for (i, record) in catalog.components.enumerated() {
      immediate[catalog.componentNames[i]] = record.args.range.map { catalog.argNames[$0] }
    }
    for component in self.retained() {
      XCTAssertEqual(immediate[component.name] ?? [], component.args, "\(component.name): args")
    }
  }

  /// Every component `ImmediateParityTests.counterparts` names (the design system's, from
  /// `meta.mjs`) is shown by a story, under its own name or its web name, unless the retained
  /// Storybook has no story for it either (the window host's `MGRoot`).
  func testEveryCounterpartHasAStoryWhereTheRetainedStorybookHasOne() throws {
    let source = try String(
      contentsOf: Self.root.appendingPathComponent("Tests/ImmediateUITests/ImmediateParityTests.swift"), encoding: .utf8)
    let start = try XCTUnwrap(source.range(of: "static let counterparts"))
    let end = try XCTUnwrap(source.range(of: "static let exempt", range: start.upperBound ..< source.endIndex))
    let table = String(source[start.upperBound ..< end.lowerBound])
    let pattern = try NSRegularExpression(pattern: #"^\s*"([A-Za-z]+)":\s*""#, options: .anchorsMatchLines)
    let keys = pattern.matches(in: table, range: NSRange(table.startIndex..., in: table)).compactMap {
      Range($0.range(at: 1), in: table).map { String(table[$0]) }
    }
    XCTAssertGreaterThan(keys.count, 40)

    let catalog = ImmediateStorybook.Catalog.shared
    var shown = Set(catalog.componentNames)
    for record in catalog.components where !record.web.isEmpty { shown.insert(Self.string(record.web)) }
    let retained = Storybook.StoryRegistry.catalog().components
    var retainedNames = Set(retained.map(\.name))
    for component in retained { if let web = component.webName { retainedNames.insert(web) } }

    var missing: [String] = []
    var hostOnly: [String] = []
    for key in keys where !shown.contains(key) {
      if retainedNames.contains(key) { missing.append(key) } else { hostOnly.append(key) }
    }
    XCTAssertEqual(missing, [], "counterparts the retained Storybook shows and this one does not")
    print("ParityTests: counterparts with no story in either Storybook: \(hostOnly.sorted().joined(separator: ", "))")
  }
}
