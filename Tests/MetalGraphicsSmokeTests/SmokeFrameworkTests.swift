import Synchronization
import Foundation
import MetalGraphicsAutomationProtocol
@testable import MetalGraphicsSmoke
import Testing

/// An app made of a few commands and labels: it records every request, so tests see the batching.
final class FakeDriver: SmokeDriver, @unchecked Sendable {
  let context = SmokeContext(backend: .inProcess, capabilities: [])
  var requests: [(String, [String: AutomationValue])] = []
  var shown: Set<String> = ["Lights", "Outliner"]
  var objects: [AutomationValue] = [["id": "a1", "name": "Cube"]]
  var shading = "lit"
  var fresh = 0
  /// Labels clicked, in order: what actually ran, not only what was asked for.
  var clicked: [String] = []

  func launch(app: String, arguments: [String: AutomationValue]) async throws {}
  func fresh() async throws { fresh += 1 }
  func tick() async {}
  func close() async {}

  func call(_ tool: String, _ arguments: [String: AutomationValue]) async throws -> AutomationValue {
    requests.append((tool, arguments))
    return respond(tool, arguments)
  }

  func respond(_ tool: String, _ arguments: [String: AutomationValue]) -> AutomationValue {
    switch tool {
    case "windows": return ["windows": [["id": "w1", "scene": "main"]]]
    case "batch":
      var results: [AutomationValue] = []
      for (index, action) in (arguments["actions"]?.array ?? []).enumerated() {
        var fields = action.object ?? [:]
        let op = fields.removeValue(forKey: "op")?.string ?? ""
        let result = respond(op, fields)
        if result["error"] != .null { return ["completed": false, "failedIndex": .number(Double(index)), "results": .array(results), "error": result["error"]] }
        results.append(result)
      }
      return ["completed": true, "results": .array(results)]
    case "act":
      if arguments["action"] == "click", let label = arguments["label"]?.string, !shown.contains(label) {
        return ["error": ["code": "element_not_found", "message": .string("No element labelled \(label)")]]
      }
      if arguments["action"] == "click", let label = arguments["label"]?.string { clicked.append(label) }
      if arguments["action"] == "key" { return ["menu": ["Edit", "Undo"], "completed": true, "settled": true] }
      return ["completed": true, "settled": true]
    case "wait":
      let label = arguments["label"]?.string ?? ""
      let absent = arguments["absent"]?.bool == true
      return shown.contains(label) != absent ? ["satisfied": true] : ["error": ["code": "wait_timeout", "message": "The condition did not hold"]]
    case "command":
      switch arguments["name"]?.string {
      case nil: return ["commands": ["scene.add", "scene.inspect", "scene.renameObject", "viewport.setShading"]]
      case "scene.add":
        let name = arguments["arguments"]?["name"].string ?? "Object"
        objects.append(["id": .string("o\(objects.count)"), "name": .string(name)])
        shown.insert(name)
        return objects.last!
      case "scene.renameObject":
        let id = arguments["arguments"]?["id"]
        guard let index = objects.firstIndex(where: { $0["id"] == id }) else {
          return ["error": ["code": "object_not_found", "message": .string("no object \(id?.compact ?? "")")]]
        }
        let name = arguments["arguments"]?["name"].string ?? ""
        objects[index] = ["id": id ?? .null, "name": .string(name)]
        shown.insert(name)
        return objects[index]
      case "scene.inspect": return ["objects": .array(objects)]
      case "viewport.setShading":
        shading = arguments["arguments"]?["shading"].string ?? shading
        return ["shading": .string(shading)]
      default: return ["error": ["code": "unknown_command", "message": "unknown"]]
      }
    default: return [:]
    }
  }
}

@Suite struct SmokeFrameworkTests {
  private func run(_ check: SmokeCheck, _ driver: FakeDriver = FakeDriver(), batching: Bool = true) async -> CheckResult {
    let session = SmokeSession(driver: driver)
    try? await session.refreshWindow()
    return await SmokeRunner.run(check, in: session, batching: batching)
  }

  @Test func buildersUnrollForIfAndFragments() {
    let open = Steps { Click("Lights"); Expect(.shown("Ray-traced shadows")) }
    let verbose = true
    let check = Scenario("rail") {
      for tile in ["Inspector", "Lights"] { Click(tile) }
      if verbose { Capture("after") }
      open
      Press("⌘Z").ran("Edit › Undo")
    }
    guard case .scenario(let steps) = check.body else { Issue.record("not a scenario"); return }
    #expect(steps.map(\.name) == ["Click “Inspector”", "Click “Lights”", "Capture after", "Click “Lights”", "Expect “Ray-traced shadows” shown", "Press ⌘Z"])
    #expect(steps[5].request["key"] == "z" && steps[5].request["modifiers"] == ["command"])
    #expect(steps[5].expectedMenu == ["Edit", "Undo"])
  }

  @Test func commandsAreSpelledAsCallsAndRefsAsMembers() {
    let ball = Ref("ball")
    let step = Run.scene.renameObject(id: ball.id, name: "Hero")
    #expect(step.kind == .command)
    #expect(step.request["name"] == "scene.renameObject")
    #expect(step.request["arguments"] == ["id": "$ball.id", "name": "Hero"])
    #expect(step.refNames == ["ball"])
  }

  @Test func refsResolveByDottedPath() throws {
    let refs: [String: AutomationValue] = ["scene": ["objects": [["id": "x"], ["id": "y"]]]]
    #expect(try AutomationValue("$scene.objects.1.id").resolving(refs) == "y")
    #expect(try AutomationValue("$$literal").resolving(refs) == "$literal")
    #expect(throws: SmokeFailure.self) { try AutomationValue("$missing.id").resolving(refs) }
  }

  @Test func expectationsDescribeWhatIsWrong() {
    let result: AutomationValue = ["pitch": 1.5708, "shading": "clay", "objects": [], "hover": .null]
    let field = Field()
    #expect((field.pitch ≈ .pi / 2).failure(in: result) == nil)
    #expect((field.shading == "clay").failure(in: result) == nil)
    #expect((field.objects == []).failure(in: result) == nil)
    #expect((field.hover != nil).failure(in: result) == "hover is null")
    #expect((field.shading == "lit").failure(in: result) == "shading is \"clay\", expected \"lit\"")
  }

  @Test func keyChordsParseGlyphs() {
    #expect(KeyChord("⌘⇧K") == KeyChord(key: "k", modifiers: ["command", "shift"]))
    #expect(KeyChord("⌥4") == KeyChord(key: "4", modifiers: ["option"]))
    #expect(KeyChord("escape").key == "escape")
    #expect(KeyChord("⌘⇧K").text == "⌘⇧K")
  }

  @Test func scenariosRoundTripThroughJSON() throws {
    let ball = Ref("ball")
    let check = Scenario("add and rename", .needs(.process)) {
      Run.scene.add(shape: "sphere", name: "Ball").saved(as: ball).until(.shown("Ball"))
      Run.scene.renameObject(id: ball.id, name: "Hero").expect { $0.name == "Hero" }
      Press("⌘Z").ran("Edit › Undo")
      Click("Rotate", type: "HittableView").expectChange(label: "Rotate", "selected", from: false, to: true)
      TypeText(into: "Name", "Ada").window("immediate")
      Menu("Story › Panels › Controls")
      Wait(.gone("Ball"), timeout: 2)
      Wait(Run.chart.inspect(chart: "Line chart")) { $0.hover != nil }
      Expect(.element("Move", type: "HittableView", ["selected": true]))
      Defer { Run.viewport.setShading(shading: "lit") }
      Run.scene.new().fails(with: "unsaved_changes")
      Capture("end")
      Relaunch()
    }
    let json = try check.json
    let decoded = try SmokeCheck(json: json)
    #expect(try decoded.json == json)
    #expect(decoded.needs == [.process])
    #expect(json["steps"].array?[0] == ["run": "scene.add", "arguments": ["shape": "sphere", "name": "Ball"], "saveAs": "ball", "until": ["shown": "Ball"]])
    #expect(json["steps"].array?[2] == ["press": "⌘Z", "ran": "Edit › Undo"])
  }

  @Test func customStepsCannotBeSavedAsJSON() {
    let check = Scenario("swift") { Custom("logic") { _ in } }
    #expect(throws: SmokeFailure.self) { try check.json }
  }

  @Test func plainStepsGoInOneBatchAndRefsSplitIt() async {
    let driver = FakeDriver()
    let ball = Ref("ball")
    let result = await run(Scenario("flow") {
      Click("Lights")
      Expect(.shown("Outliner"))
      Run.scene.add(shape: "sphere", name: "Ball").saved(as: ball)
      Run.scene.renameObject(id: ball.id, name: "Hero")  // reads a ref saved in the batch: a new one
      Expect(.shown("Hero"))
    }, driver)
    #expect(result.status == .passed, "\(result.message ?? "")")
    let batches = driver.requests.filter { $0.0 == "batch" }.map { $0.1["actions"]?.array?.count ?? 0 }
    #expect(batches == [3, 2])
    #expect(result.steps.map(\.number) == [1, 2, 3, 4, 5])
  }

  @Test func watchingRunsEveryStepAloneAndNamesIt() async {
    let driver = FakeDriver()
    let lines = Mutex<[String]>([])
    let session = SmokeSession(driver: driver)
    try? await driver.launch(app: "Fake", arguments: [:])
    let result = await SmokeRunner.run(Scenario("watched") {
      Click("Lights")
      Expect(.shown("Outliner"))
    }, in: session, pace: 0.001, narrate: { line in lines.withLock { $0.append(line) } })
    #expect(result.status == .passed, "\(result.message ?? "")")
    #expect(!driver.requests.contains { $0.0 == "batch" })
    #expect(lines.withLock { $0 } == ["    1/2 Click “Lights”", "    2/2 Expect “Outliner” shown"])
  }

  @Test func theFirstFailureNamesItsStepAndCleanupStillRuns() async {
    let driver = FakeDriver()
    let result = await run(Scenario("broken") {
      Run.viewport.setShading(shading: "clay")
      Defer { Run.viewport.setShading(shading: "lit") }
      Click("Lights")
      Click("Nowhere")
      Click("Outliner")
    }, driver)
    #expect(result.status == .failed)
    #expect(result.message?.hasPrefix("step 3/4 Click “Nowhere”: element_not_found") == true, "\(result.message ?? "")")
    #expect(driver.shading == "lit", "the Defer block ran after the failure")
    #expect(driver.clicked == ["Lights"], "nothing after the failing step ran")
  }

  @Test func aBatchedFailureNamesTheRightStep() async {
    for batching in [true, false] {
      let result = await run(Scenario("batched") {
        Click("Lights")
        Expect(.shown("Outliner"))
        Expect(.shown("Missing"))
        Click("Lights")
      }, batching: batching)
      #expect(result.message?.hasPrefix("step 3/4 Expect “Missing” shown: does not hold") == true, "\(result.message ?? "")")
    }
  }

  @Test func anExpectedErrorPasses() async {
    let result = await run(Scenario("refused") {
      Run.scene.renameObject(id: "nope", name: "X").fails(with: "object_not_found")
    })
    #expect(result.status == .passed, "\(result.message ?? "")")
  }

  @Test func anUnknownCommandIsCaughtBeforeTheFirstStep() async {
    let driver = FakeDriver()
    let result = await run(Scenario("typo") { Click("Lights"); Run.scene.ad(shape: "cube") }, driver)
    #expect(result.message == "unknown command scene.ad, did you mean scene.add?")
    #expect(!driver.requests.contains { $0.0 == "act" || $0.0 == "batch" })
  }

  @Test func savedResultsFeedLaterSteps() async {
    let scene = Ref("scene")
    let result = await run(Scenario("refs") {
      Run.scene.inspect().saved(as: scene)
      Custom("first object") { _ in }
      Run.scene.renameObject(id: scene["objects.0.id"], name: "Renamed")
        .expect { $0.name == "Renamed"; $0.id == "a1" }
    })
    #expect(result.status == .passed, "\(result.message ?? "")")
  }

  @Test func freshnessIgnoresWhatChangesOnItsOwn() throws {
    let first: AutomationValue = ["scene.inspect": ["revision": 1, "id": "1F5F2B4A-2C3B-4E5D-9F00-000000000001", "objects": ["Cube"]]]
    let later: AutomationValue = ["scene.inspect": ["revision": 9, "id": "2F5F2B4A-2C3B-4E5D-9F00-000000000002", "objects": ["Cube"]]]
    try SmokeRunner.compare(SmokeRunner.normalized(first), SmokeRunner.normalized(later))
    try SmokeRunner.compare(SmokeRunner.normalized(["label": "GPU 4.20 ms · 3 objects"]), SmokeRunner.normalized(["label": "GPU — · 3 objects"]))
    let leaked: AutomationValue = ["scene.inspect": ["objects": ["Cube", "Smoke Ball"]]]
    #expect(throws: SmokeFailure.self) { try SmokeRunner.compare(SmokeRunner.normalized(first), SmokeRunner.normalized(leaked)) }
  }

  /// In memory the app's frames go by at once, but what it works out in the background takes real time.
  @Test func aWaitInMemoryLastsRealTimeToo() async throws {
    let session = SmokeSession(driver: FakeDriver())
    #expect(session.context.backend == .inProcess)
    let done = ProcessInfo.processInfo.systemUptime + 0.2
    try await session.eventually("what was worked out", timeout: 5, equals: true) { ProcessInfo.processInfo.systemUptime >= done }
    await #expect(throws: SmokeFailure.self) { try await session.eventually("nothing", timeout: 0.05, equals: true) { false } }
  }

  @Test func aSuiteSkipsWhatItsDriverCannotDo() async {
    let suite = SmokeSuite("Fake") { _ in
      Scenario("in memory") { Click("Lights") }
      Scenario("needs a process", .needs(.process)) { Relaunch() }
    }
    #expect(suite.checkNames(for: .inProcess) == [SmokeRunner.idleCheck, "in memory", SmokeRunner.freshnessCheck, SmokeRunner.auditCheck])
  }
}
