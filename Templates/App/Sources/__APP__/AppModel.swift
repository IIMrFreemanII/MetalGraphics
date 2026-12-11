import MetalGraphicsLib
import ReactiveUI
import __APP__Core

/// The app's state, shared by every window: components read it, and every edit — a button's or an
/// automation command's — goes through `AppActions`, so both take the same path.
@Model
final class AppModel {
  static let shared = AppModel()

  var list: TaskList = TaskList()

  func reset() {
    self.list = TaskList()
  }
}

/// The app's edits. The UI's handlers and the `__app__.*` commands both call these.
enum AppActions {
  @discardableResult
  static func add(_ title: String, in model: AppModel = .shared) throws -> TaskItem {
    var list = model.list
    let item = try list.add(title)
    model.list = list
    return item
  }

  static func remove(id: Int, in model: AppModel = .shared) throws {
    var list = model.list
    try list.remove(id: id)
    model.list = list
  }
}
