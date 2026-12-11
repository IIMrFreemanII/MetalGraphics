import MetalGraphicsLib
import ReactiveUI
import __APP__Core

/// The window's content: a field to add a task, and the list. It mirrors the model's tasks into
/// `@State` (a list over a model's array; the ui-authoring skill, §2).
@Component
final class RootView: SingleChildElement {
  let model: AppModel
  @State var tasks: [TaskItem] = []
  @State var draft: String = ""

  init(model: AppModel) {
    self.model = model
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    VStack(alignment: .leading, spacing: Theme.current.spacing.md) {
      HStack(spacing: Theme.current.spacing.sm) {
        TextField("New task", text: $draft)
          .onSubmit { self.add() }
        Button("Add") { self.add() }
          .buttonStyle(.borderedProminent)
      }
      Text("\(self.tasks.count) tasks")
        .foregroundColor(.secondaryLabel)
      VList(alignment: .leading, spacing: Theme.current.spacing.xxs, items: self.tasks) { task in
        TaskRow(task: task)
      }
    }
    .padding(Theme.current.spacing.lg)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  func add() {
    guard (try? AppActions.add(self.draft, in: self.model)) != nil else { return }
    self.draft = ""
  }

  override func onMount(_ context: UIContext) {
    self.model.__observers(named: "list").add(self, token: 0)
    self.tasks = self.model.list.items
  }

  override func onUnmount(_ context: UIContext) {
    self.model.__observers(named: "list").remove(self)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    if self.tasks != self.model.list.items { self.tasks = self.model.list.items }
  }
}

/// One task: its title and a Delete button (found by automation as "Delete" within the title).
@Component
final class TaskRow: SingleChildElement {
  let task: TaskItem

  init(task: TaskItem) {
    self.task = task
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: Theme.current.spacing.sm) {
      Text(self.task.title)
      Button("Delete") { try? AppActions.remove(id: self.task.id) }
        .buttonStyle(.borderless)
    }
  }
}
