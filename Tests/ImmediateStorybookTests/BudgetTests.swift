import Darwin
import Foundation
@testable import ImmediateStorybook
@testable import ImmediateUI
@testable import MetalGraphicsCore
@testable import MetalGraphicsLib
import XCTest

/// The data-oriented budget, for the whole app: after warm-up, a steady frame of the Storybook
/// (title bar, sidebar, the story on the canvas and every addon panel in turn, Docs) allocates
/// nothing. Release only: `swift test -c release -Xswiftc -enable-testing --filter
/// ImmediateStorybookTests.BudgetTests`. A debug build boxes what closures capture, which an
/// optimised one keeps on the stack. Like `ImmediateBudgetTests`, it measures the window's update
/// and layout, the frame closure and everything it records; drawing is `Graphics2D`'s, measured
/// by its own tests.
final class BudgetTests: StorybookTestCase {
  /// The stories measured: a control, a toggle, a table, the code editor, the dock, glass, a calendar,
  /// and the chat and editor chrome components.
  private static let stories = [
    "Button/Styles", "Toggle/On", "Table/People", "CodeEditor/Swift", "DockArea/Workspace", "Glass/Popover", "CalendarView/October",
    "ChatMessage/Assistant", "MarkdownText/Reply", "DiffView/Default", "CompletionList/Candidates", "ToolCallCard/Expanded",
    "ChatComposer/Running",
  ]
  private static let panels = ["controls", "actions", "source", "inspector", "interactions"]
  /// `StorybookState.appearances`: Auto and Both.
  private static let appearances = [0, 3]
  /// How many offenders' call stacks `BUDGET_TRACE=1` has printed.
  private nonisolated(unsafe) static var traced = 0

  /// Allocations over `frames` updates of the Storybook window, as the window's thread runs them.
  private func allocations(frames: Int = 10) throws -> Int {
    let renderer = self.window.renderer
    let content = try XCTUnwrap(renderer.content as? ImmediateContent)
    let graphics = try XCTUnwrap(renderer.graphics2D)
    let input = renderer.input
    let size = renderer.windowSize
    let trace = ProcessInfo.processInfo.environment["BUDGET_TRACE"] == "1"
    let measured = self.window.perform {
      AllocationCounter.measure(trace: trace) {
        for _ in 0 ..< frames {
          content.update(size: size, input: input, graphics: graphics)
          input.endFrame()
        }
      }
    }
    return try XCTUnwrap(measured, "the malloc zone can't be wrapped here")
  }

  /// Frames of update and layout run before a measurement: past the text cache's eviction age
  /// (120 frames) and one of the pools' sixty-frame sweeps, so what the last story left behind is
  /// freed. That is an amortised cost of changing story, not a steady frame's.
  private static let warmFrames = 200

  private func warm() throws {
    let renderer = self.window.renderer
    let content = try XCTUnwrap(renderer.content as? ImmediateContent)
    let graphics = try XCTUnwrap(renderer.graphics2D)
    let input = renderer.input
    let size = renderer.windowSize
    self.window.perform {
      for _ in 0 ..< Self.warmFrames {
        content.update(size: size, input: input, graphics: graphics)
        input.endFrame()
      }
    }
  }

  /// Warms what `selection` shows, and counts a steady frame of it.
  private func steadyAllocations(_ label: String) throws -> Int {
    self.settle()
    self.app.step(frames: 8)
    self.settle()
    try self.warm()
    let count = try self.allocations()
    if count != 0 {
      print("BudgetTests: \(label): \(count) allocations in 10 frames")
      if ProcessInfo.processInfo.environment["BUDGET_TRACE"] == "1", Self.traced < 4 {
        Self.traced += 1
        print(AllocationCounter.traces())
      }
    }
    return count
  }

  private func requireRelease() throws {
    #if DEBUG
    throw XCTSkip("allocations are counted in release builds: swift test -c release -Xswiftc -enable-testing")
    #endif
    let sanity = AllocationCounter.measure { UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 8).deallocate() } ?? 0
    try XCTSkipIf(sanity == 0, "the counter sees no allocations here")
  }

  func testSteadyFramesAllocateNothingOnTheCanvasWithEveryPanel() throws {
    try self.requireRelease()
    var offenders: [String: Int] = [:]
    for story in Self.stories {
      try StorybookAutomation.select(story)
      for appearance in Self.appearances {
        Store.edit { $0.setAppearance(appearance) }
        for panel in Self.panels {
          StoryDock.show(panel)
          Store.wake()
          let label = "\(story) appearance \(StorybookState.appearances[appearance]) panel \(panel)"
          let count = try self.steadyAllocations(label)
          if count != 0 { offenders[label] = count }
        }
      }
    }
    XCTAssertEqual(offenders, [:], "a steady frame allocates nothing")
  }

  /// The Animation group's stress story, running: 100 dots moving with the curve and the frame
  /// statistics, a steady frame allocates nothing (it never idles, so it is not settled).
  func testSteadyFramesAllocateNothingWhileTheStressStoryRuns() throws {
    try self.requireRelease()
    var offenders: [String: Int] = [:]
    for appearance in Self.appearances {
      try StorybookAutomation.select("AnimationStress/100")
      Store.edit { $0.setAppearance(appearance) }
      try StorybookAutomation.setArg("running", true)
      try StorybookAutomation.setArg("frames", 100_000)
      self.app.step(frames: 30)
      try self.warm()
      let count = try self.allocations()
      if count != 0 { offenders["appearance \(StorybookState.appearances[appearance])"] = count }
    }
    XCTAssertEqual(offenders, [:], "a running stress frame allocates nothing")
  }

  func testSteadyFramesAllocateNothingInDocs() throws {
    try self.requireRelease()
    try StorybookAutomation.select("Toggle/On")
    StoryCommands.showDocs()
    Store.wake()
    XCTAssertEqual(try self.steadyAllocations("Toggle docs"), 0, "a steady Docs frame allocates nothing")
    StoryCommands.showCanvas()
  }
}

/// Counts heap allocations made while `body` runs, through libmalloc's `malloc_logger` hook (what
/// malloc stack logging uses). The same as `ImmediateUITests`' counter, which this test target
/// can't share; with `trace` it also keeps the call stacks of the first few allocations, to name
/// the allocator (`BUDGET_TRACE=1`).
enum AllocationCounter {
  nonisolated(unsafe) static var count = 0
  nonisolated(unsafe) static var counting = false
  nonisolated(unsafe) static var tracing = false
  static let depth = 24
  static let kept = 4
  nonisolated(unsafe) static let stacks = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: depth * kept)

  private static let allocBit: UInt32 = 2

  static func measure(trace: Bool = false, _ body: () -> Void) -> Int? {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger") else { return nil }
    typealias Logger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
    let slot = symbol.assumingMemoryBound(to: Optional<Logger>.self)
    let previous = slot.pointee
    let logger: Logger = { type, _, _, _, _, _ in
      guard AllocationCounter.counting, type & AllocationCounter.allocBit != 0 else { return }
      if AllocationCounter.tracing, AllocationCounter.count < AllocationCounter.kept {
        AllocationCounter.counting = false
        backtrace(AllocationCounter.stacks + AllocationCounter.count * AllocationCounter.depth, Int32(AllocationCounter.depth))
        AllocationCounter.counting = true
      }
      AllocationCounter.count += 1
    }
    count = 0
    tracing = trace
    for i in 0 ..< depth * kept { stacks[i] = nil }
    slot.pointee = logger
    counting = true
    body()
    counting = false
    slot.pointee = previous
    return count
  }

  /// The kept call stacks, one line per frame.
  static func traces() -> String {
    var text = ""
    for n in 0 ..< min(count, kept) {
      text += "  allocation \(n):\n"
      var frames: [UnsafeMutableRawPointer?] = (0 ..< depth).compactMap { stacks[n * depth + $0] }
      guard let names = backtrace_symbols(&frames, Int32(frames.count)) else { continue }
      for i in 0 ..< frames.count { text += "    \(String(cString: names[i]!))\n" }
      Darwin.free(names)
    }
    return text
  }
}
