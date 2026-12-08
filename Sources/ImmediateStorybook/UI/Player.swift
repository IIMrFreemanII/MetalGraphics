import Foundation
import ImmediateUI
import MetalGraphicsCore
import simd

/// Where a story's play function stands. `results` has one entry per step of the story `story`:
/// "" not run, "running", "pass", or why it failed. Touched only under `Store.state`.
struct PlayState {
  /// The global story index the results are of; -1 before any run.
  var story = -1
  var results: [String] = []
  var running = false
  /// The step to run next, and how many frames it has waited for what it needs.
  var index = 0
  var waited = 0

  /// "pass" on every step of the story that was run.
  var passed: Bool { !self.results.isEmpty && !self.running && self.results.allSatisfy { $0 == "pass" } }
  var failed: Bool { self.results.contains { $0 != "" && $0 != "running" && $0 != "pass" } }
}

/// Runs the shown story's play function against the canvas, a step per frame, with the window's
/// own pointer events (`WindowHandle.send`), as the user's would arrive. A click or a hover is
/// sent at the middle of the story's node with the label; the frame after it, the next step looks
/// at what the click did, and waits up to `patience` frames for it. A failed step ends the run, as
/// a failed assertion ends a play function.
enum Player {
  /// Frames a step waits for its node or its result.
  static let patience = 10

  /// Resets the story's args and starts its steps from the first. False when it has none.
  @discardableResult
  static func start(_ s: inout StorybookState) -> Bool {
    let n = Int(Catalog.shared.stories[s.story].play.count)
    guard n > 0 else { return false }
    s.resetArgs()
    s.play = PlayState(story: s.story, results: Array(repeating: "", count: n), running: true, index: 0, waited: 0)
    return true
  }

  /// One step, in the frame that recorded the canvas: `id` is the capture to look in, recorded at
  /// the nesting this is called at. `canSend`: the canvas is in the window the handle is of.
  static func advance(_ ui: ImmediateContext, _ s: inout StorybookState, capture id: ImText, canSend: Bool) {
    guard s.play.running else { return }
    ui.requestFrame()
    let catalog = Catalog.shared
    guard s.play.story == s.story else { s.play.running = false; return }
    let record = catalog.stories[s.story]
    let i = s.play.index
    guard i < Int(record.play.count) else { s.play.running = false; return }
    let at = Int(record.play.start) + i
    let step = catalog.play[at]
    if s.play.results[i] != "running" { s.play.results[i] = "running" }

    var failure: String?
    var done = false
    switch step {
    case .click(let label), .hover(let label):
      if let center = ui.nodeCenter(captured: id, label: label) {
        if canSend, !s.hasDetached {
          if case .click = step {
            Store.send(.pointer(center, inView: true))
            Store.send(.mouseDown(.left, center, inView: true, clickCount: 1))
            Store.send(.mouseUp(.left, center, inView: true))
          } else {
            Store.send(.pointer(center, inView: true))
          }
          done = true
        } else {
          // A panel in a window of its own is a sheet over this one: it takes no input meanwhile.
          failure = canSend ? "a torn-out panel's window blocks this one" : "the canvas is in another window"
        }
      } else if s.play.waited >= patience {
        failure = "no “\(catalog.playText[at])” in the story"
      }
    case .expect(let text):
      if ui.nodeCenter(captured: id, label: text) != nil {
        done = true
      } else if s.play.waited >= patience {
        failure = "“\(catalog.playText[at])” is not shown"
      }
    case .expectArg(let arg, let value):
      let index = Int(arg)
      let actual = s.args.values[index]
      let matches = value.kind == 0
        ? s.args[text: index] == catalog.textDefaults[Int(value.slot)]
        : actual.kind == value.kind && actual.number == value.number && actual.color == value.color
      if matches {
        done = true
      } else if s.play.waited >= patience {
        let name = catalog.argNames[Int(catalog.components[s.component].args.start) + index]
        failure = "\(name) is \(catalog.display(s.args, component: s.component, index: index))"
      }
    case .expectAction:
      let newest = s.actions.newestName
      if newest == catalog.playText[at] {
        done = true
      } else if s.play.waited >= patience {
        failure = "newest action is \(newest.map { "“\($0)”" } ?? "none")"
      }
    }

    if let failure {
      s.play.results[i] = failure
      s.play.running = false
    } else if done {
      s.play.results[i] = "pass"
      s.play.index += 1
      s.play.waited = 0
      if s.play.index >= Int(record.play.count) { s.play.running = false }
    } else {
      s.play.waited += 1
    }
  }
}
