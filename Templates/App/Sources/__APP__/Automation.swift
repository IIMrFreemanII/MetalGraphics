import Foundation
import MetalGraphicsAutomation
import __APP__Core

/// The app's automation commands: every user action, on the UI's own path (`AppActions`), and
/// the state `relaunch` keeps. docs/Automation.md lists them.
enum __APP__Automation {
  @MainActor static var commands: [String: AutomationHost.Command] {
    [
      "__app__.inspect": { _ in inspect() },
      "__app__.add": { a in
        guard let title = a["title"].string else { throw invalid("__app__.add needs a title.") }
        do {
          let item = try AppActions.add(title)
          return inspect(adding: ["added": value(item)])
        } catch TaskList.Failure.emptyTitle {
          throw invalid("The title is empty.")
        }
      },
      "__app__.remove": { a in
        guard let id = a["id"].number.map(Int.init) else { throw invalid("__app__.remove needs an id.") }
        do {
          try AppActions.remove(id: id)
          return inspect()
        } catch TaskList.Failure.notFound {
          throw AutomationError("not_found", "No task with id \(id).")
        }
      },
      "state.save": { _ in
        let data = try JSONEncoder().encode(AppModel.shared.list)
        return ["list": .string(String(decoding: data, as: UTF8.self))]
      },
      "state.restore": { a in
        guard let text = a["list"].string else { return inspect() }
        AppModel.shared.list = try JSONDecoder().decode(TaskList.self, from: Data(text.utf8))
        return inspect()
      },
    ]
  }

  /// The tasks and the list's revision, which every edit advances.
  @MainActor static func inspect(adding extra: [String: AutomationValue] = [:]) -> AutomationValue {
    let list = AppModel.shared.list
    var result: [String: AutomationValue] = [
      "tasks": .array(list.items.map(value)),
      "count": .number(Double(list.items.count)),
      "revision": .number(Double(list.revision)),
    ]
    result.merge(extra) { _, new in new }
    return .object(result)
  }

  static func value(_ item: TaskItem) -> AutomationValue {
    ["id": .number(Double(item.id)), "title": .string(item.title)]
  }

  static func invalid(_ message: String) -> AutomationError { AutomationError("invalid_argument", message) }
}
