import Foundation
import MetalGraphicsAutomationProtocol

/// One operation of a scenario: real input, a command, a menu item, a wait, an expectation, a
/// capture, a relaunch, cleanup, or plain Swift. A value: the runner numbers it, logs it, batches
/// it with its neighbours and saves it as JSON (all but `Custom`).
public struct Step: Sendable {
  public enum Kind: String, Sendable { case act, command, menu, wait, expect, capture, relaunch, `defer`, custom }

  public var kind: Kind
  /// The tool's arguments: `act` (action, label, type, key, modifiers, text), `command` (name,
  /// arguments), `menu` (path), `capture` (name).
  public var request: [String: AutomationValue]
  public var condition: Condition?
  public var saveAs: String?
  public var until: Condition?
  public var expectations: [Expectation] = []
  public var failsWith: String?
  public var expectedMenu: [String]?
  public var expectedChange: AutomationValue?
  public var unsettledAllowed = false
  /// Cleanup steps (`Defer`).
  public var children: [Step] = []
  public var body: (@Sendable (SmokeSession) async throws -> Void)?
  public var name: String

  init(_ kind: Kind, _ name: String, _ request: [String: AutomationValue] = [:]) {
    self.kind = kind; self.name = name; self.request = request
  }

  /// The commands the step names, for the check before the first step.
  var commandNames: [String] {
    var names: [String] = []
    if kind == .command, let name = request["name"]?.string { names.append(name) }
    if let command = condition?.command { names.append(command) }
    return names + children.flatMap(\.commandNames)
  }

  /// Steps that must not be saved as JSON (plain Swift).
  var isSerializable: Bool { kind != .custom && children.allSatisfy(\.isSerializable) }
}

// MARK: - Steps

/// A click on the element with this label (and type).
public func Click(_ label: String, type: String? = nil) -> Step {
  var request: [String: AutomationValue] = ["action": "click", "label": .string(label)]
  if let type { request["type"] = .string(type) }
  return Step(.act, "Click “\(label)”" + (type.map { " (\($0))" } ?? ""), request)
}

/// The pointer moved over the element with this label (hover).
public func Hover(_ label: String, type: String? = nil) -> Step {
  var request: [String: AutomationValue] = ["action": "pointer", "label": .string(label)]
  if let type { request["type"] = .string(type) }
  return Step(.act, "Hover “\(label)”", request)
}

/// Text typed into the field with this label (its prompt counts).
public func TypeText(into label: String, _ text: String) -> Step {
  Step(.act, "Type “\(text)” into “\(label)”", ["action": "type", "label": .string(label), "text": .string(text)])
}

/// A key with modifiers, as the menu bar writes it: `Press("⌘D")`, `Press("⌥4")`, `Press("escape")`.
/// A ⌘ or ⌃ key runs its menu item and waits for it.
public func Press(_ chord: String) -> Step {
  let parsed = KeyChord(chord)
  return Step(.act, "Press \(parsed.text)", ["action": "key", "key": .string(parsed.key), "modifiers": .array(parsed.modifiers.map(AutomationValue.string))])
}

/// A native menu item by its path: `Menu("Story › Panels › Controls")`.
public func Menu(_ path: String) -> Step {
  let parts = menuPath(path)
  return Step(.menu, "Menu " + parts.joined(separator: " › "), ["action": "menu", "path": .string(parts.joined(separator: " > "))])
}

/// Waits until the condition holds (`timeout` seconds, 5 by default; headless, of the app's own time).
public func Wait(_ condition: Condition, timeout: Double? = nil) -> Step {
  var step = Step(.wait, "Wait " + condition.describe)
  step.condition = timeout.map { condition.timeout($0) } ?? condition
  return step
}

/// Waits until a command's result has these fields: `Wait(Run.chart.inspect(chart: "Line")) { $0.hover != nil }`.
public func Wait(_ command: Step, timeout: Double? = nil, @ExpectationBuilder _ expectations: (Field) -> [Expectation]) -> Step {
  var condition = Condition(kind: .command)
  condition.command = command.request["name"]?.string
  condition.arguments = command.request["arguments"] ?? [:]
  condition.expectations = expectations(Field())
  condition.timeout = timeout
  var step = Step(.wait, "Wait " + condition.describe)
  step.condition = condition
  return step
}

/// Fails unless the condition holds now.
public func Expect(_ condition: Condition) -> Step {
  var step = Step(.expect, "Expect " + condition.describe)
  step.condition = condition.timeout(0)
  return step
}

/// A PNG of the window, checked to be a real image, kept in the run's output folder.
public func Capture(_ name: String) -> Step { Step(.capture, "Capture \(name)", ["name": .string(name)]) }

/// The app quits and launches again with its state (needs a process: `.needs(.process)`).
public func Relaunch() -> Step { Step(.relaunch, "Relaunch") }

/// Cleanup, run when the scenario ends (after a failure too), latest first; only if the scenario
/// got this far.
public func Defer(@StepBuilder _ steps: () -> [Step]) -> Step {
  var step = Step(.defer, "Defer")
  step.children = steps()
  return step
}

/// Plain Swift, for logic a step list cannot say. The scenario can no longer be saved as JSON.
public func Custom(_ name: String, _ body: @escaping @Sendable (SmokeSession) async throws -> Void) -> Step {
  var step = Step(.custom, name)
  step.body = body
  return step
}

// MARK: - Commands: `Run.scene.add(shape: "sphere")`

/// Builds a command step from member names and keyword arguments:
/// `Run.scene.renameObject(id: ball.id, name: "Hero")` is `scene.renameObject` with those arguments.
@dynamicMemberLookup @dynamicCallable
public struct CommandPath: Sendable {
  let parts: [String]
  public init(_ parts: [String] = []) { self.parts = parts }
  public subscript(dynamicMember member: String) -> CommandPath { CommandPath(parts + [member]) }
  public func dynamicallyCall(withKeywordArguments arguments: KeyValuePairs<String, AutomationValue>) -> Step {
    var object: [String: AutomationValue] = [:]
    for (key, value) in arguments { object[key] = value }
    return command(parts.joined(separator: "."), .object(object))
  }
}

/// The root of `Run.<group>.<name>(…)`.
public let Run = CommandPath()

/// A command by name, for names the member syntax cannot spell.
public func command(_ name: String, _ arguments: AutomationValue = [:]) -> Step {
  let shown = arguments.object?.isEmpty ?? true ? "" : " " + arguments.compact
  return Step(.command, "Run \(name)" + shown, ["name": .string(name), "arguments": arguments])
}

// MARK: - Modifiers

extension Step {
  /// Keeps the result for later steps: `$ref.field` in their arguments.
  public func saved(as ref: Ref) -> Step { var copy = self; copy.saveAs = ref.name; return copy }
  /// Waits for the condition after the action, in the same request.
  public func until(_ condition: Condition) -> Step { var copy = self; copy.until = condition; return copy }
  /// Checks fields of the result: `.expect { $0.shading == "clay" }`.
  public func expect(@ExpectationBuilder _ expectations: (Field) -> [Expectation]) -> Step {
    var copy = self; copy.expectations += expectations(Field()); return copy
  }
  /// The step must fail with this error code.
  public func fails(with code: String) -> Step { var copy = self; copy.failsWith = code; return copy }
  /// The key must have run this menu item: `.ran("Edit › Undo")`.
  public func ran(_ path: String) -> Step { var copy = self; copy.expectedMenu = menuPath(path); return copy }
  /// The action must report this change: `.expectChange(label: "Rotate", "selected", from: false, to: true)`.
  public func expectChange(label: String, _ field: String, from: AutomationValue, to: AutomationValue) -> Step {
    var copy = self
    copy.expectedChange = ["label": .string(label), "field": .string(field), "from": from, "to": to]
    return copy
  }
  /// The action must report a new element with this label in its `changes`.
  public func expectAdded(_ label: String) -> Step {
    var copy = self
    copy.expectedChange = ["added": .string(label)]
    return copy
  }
  /// The step may leave the app busy (an animation that keeps going).
  public func allowsUnsettled() -> Step { var copy = self; copy.unsettledAllowed = true; return copy }
  /// Acts in this window: a window ID or a scene ID with one open window (`"immediate"`).
  public func window(_ id: AutomationValue) -> Step { var copy = self; copy.request["window"] = id; return copy }
}

// MARK: - JSON

extension Step {
  /// The step as a JSON object: `{"click": "Lights"}`, `{"run": "scene.add", "arguments": {…}}`.
  public var json: AutomationValue {
    get throws {
      var object: [String: AutomationValue] = [:]
      let label = request["label"] ?? .null
      func target() -> AutomationValue {
        guard let type = request["type"] else { return label }
        return ["label": label, "type": type]
      }
      switch kind {
      case .act:
        switch request["action"]?.string {
        case "click": object["click"] = target()
        case "pointer": object["hover"] = target()
        case "type": object["type"] = ["into": label, "text": request["text"] ?? ""]
        case "key":
          let chord = KeyChord(key: request["key"]?.string ?? "", modifiers: (request["modifiers"]?.array ?? []).compactMap(\.string))
          object["press"] = .string(chord.text)
        default: object["act"] = .object(request)
        }
      case .command:
        object["run"] = request["name"] ?? ""
        if let arguments = request["arguments"], arguments != [:] { object["arguments"] = arguments }
      case .menu: object["menu"] = .string(menuPath(request["path"]?.string ?? "").joined(separator: " › "))
      case .wait: object["wait"] = condition?.json ?? .null
      case .expect:
        var json = condition?.json.object ?? [:]
        json.removeValue(forKey: "timeout")
        object["expect"] = .object(json)
      case .capture: object["capture"] = request["name"] ?? ""
      case .relaunch: object["relaunch"] = true
      case .defer: object["defer"] = .array(try children.map { try $0.json })
      case .custom: throw SmokeFailure("“\(name)” is plain Swift and cannot be saved as JSON")
      }
      if let window = request["window"], kind != .menu { object["window"] = window }
      if let saveAs { object["saveAs"] = .string(saveAs) }
      if let until { object["until"] = until.json }
      if !expectations.isEmpty { object["expectResult"] = .array(expectations.map(\.json)) }
      if let failsWith { object["fails"] = .string(failsWith) }
      if let expectedMenu { object["ran"] = .string(expectedMenu.joined(separator: " › ")) }
      if let expectedChange { object["expectChange"] = expectedChange }
      if unsettledAllowed { object["allowsUnsettled"] = true }
      return .object(object)
    }
  }

  public init(json: AutomationValue) throws {
    func target(_ value: AutomationValue) -> (String, String?) {
      if let label = value.string { return (label, nil) }
      return (value["label"].string ?? "", value["type"].string)
    }
    if json.object?["click"] != nil { let (label, type) = target(json["click"]); self = Click(label, type: type) }
    else if json.object?["hover"] != nil { let (label, type) = target(json["hover"]); self = Hover(label, type: type) }
    else if json["type"].object != nil { self = TypeText(into: json["type"]["into"].string ?? "", json["type"]["text"].string ?? "") }
    else if let chord = json["press"].string { self = Press(chord) }
    else if let path = json["menu"].string { self = Menu(path) }
    else if let name = json["run"].string { self = command(name, json["arguments"] == .null ? [:] : json["arguments"]) }
    else if json["wait"].object != nil {
      let condition = try Condition(json: json["wait"])
      self = Step(.wait, "Wait " + condition.describe)
      self.condition = condition
    } else if json["expect"].object != nil { self = Expect(try Condition(json: json["expect"])) }
    else if let name = json["capture"].string { self = Capture(name) }
    else if json["relaunch"].bool == true { self = Relaunch() }
    else if let children = json["defer"].array {
      self = Step(.defer, "Defer")
      self.children = try children.map(Step.init(json:))
    } else if let request = json["act"].object { self = Step(.act, "Act \(AutomationValue.object(request).compact)", request) }
    else { throw SmokeFailure("unknown step: \(json.compact)") }
    if let window = json.object?["window"] { request["window"] = window }
    saveAs = json["saveAs"].string
    if json["until"] != .null { until = try Condition(json: json["until"]) }
    expectations = try (json["expectResult"].array ?? []).map(Expectation.init(json:))
    failsWith = json["fails"].string
    expectedMenu = json["ran"].string.map(menuPath)
    if json["expectChange"] != .null { expectedChange = json["expectChange"] }
    unsettledAllowed = json["allowsUnsettled"].bool ?? false
  }
}

extension KeyChord {
  init(key: String, modifiers: [String]) { self.key = key; self.modifiers = modifiers }
}
