import MetalGraphicsCore
import MetalGraphicsLib
import ReactiveUI
import simd

// The code examples of the `ui-authoring` skill (ClaudePlugin/skills/ui-authoring/) and of
// docs/CustomElements.md and docs/CompileTimeState.md, compiled here and run by
// SkillExamplesTests. The docs quote the regions between the markers; SkillExamplesTests fails
// when a quote and its region differ, so an example cannot drift from the code.

// skill-example: component
@Component
final class Counter: SingleChildElement {
  @State var count: Int = 0
  @State var showsHint: Bool = true

  @UIElementBuilder var body: [UIElement] {
    VStack(alignment: .leading, spacing: 8) {
      Text("Count: \(self.count)")
      if self.showsHint {
        Text("Tap Add").foregroundColor(.secondaryLabel)
      }
      HStack(spacing: 8) {
        Button("Add") { self.count += 1 }
        Toggle("Hint", isOn: $showsHint)
      }
    }
  }
}
// end-skill-example

// skill-example: list
struct Todo: Identifiable, Equatable {
  let id: Int
  var title: String
}

@Component
final class TodoList: SingleChildElement {
  @State var todos: [Todo] = []
  private var nextID = 0

  @UIElementBuilder var body: [UIElement] {
    VStack(alignment: .leading, spacing: 8) {
      Text("\(self.todos.count) to do")
      VList(spacing: 4, items: self.todos) { todo in
        TodoRow(todo: todo, onRemove: { self.remove(todo) })
      }
      Button("Add") { self.add() }
    }
  }

  func add() {
    self.nextID += 1
    self.appendTodos(Todo(id: self.nextID, title: "Todo \(self.nextID)"))  // one row inserted
  }

  func remove(_ todo: Todo) {
    guard let index = self.todos.firstIndex(of: todo) else { return }
    self.removeTodos(at: index)  // one row removed
  }
}

/// A row is a component of its own: built in the list's row closure, with state of its own.
@Component
final class TodoRow: SingleChildElement {
  let todo: Todo
  let onRemove: () -> Void
  @State var done: Bool = false

  init(todo: Todo, onRemove: @escaping () -> Void) {
    self.todo = todo
    self.onRemove = onRemove
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: 8) {
      Toggle(self.todo.title, isOn: $done)
      Button("Remove") { self.onRemove() }
    }
  }
}
// end-skill-example

// skill-example: model-list
struct Memo: Identifiable, Equatable {
  let id: Int
  var title: String
}

@Model
final class MemosModel {
  var memos: [Memo] = []
}

@Component
final class MemoList: SingleChildElement {
  let model: MemosModel  // a plain `let`: subscribed by hand, not @Bindable
  @State var memos: [Memo] = []

  init(model: MemosModel) {
    self.model = model
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    VList(spacing: 0, items: self.memos) { memo in
      Text(memo.title)
    }
  }

  override func onMount(_ context: UIContext) {
    self.model.__observers(named: "memos").add(self, token: 0)
    self.memos = self.model.memos
  }

  override func onUnmount(_ context: UIContext) {
    self.model.__observers(named: "memos").remove(self)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    if self.memos != self.model.memos { self.memos = self.model.memos }
  }
}
// end-skill-example

// skill-example: sheet
@Component
final class RenameButton: SingleChildElement {
  @State var name: String = "Notes"
  @State var renaming: Bool = false

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: 8) {
      Text(self.name)
      Button("Rename…") { self.renaming = true }
        .sheet(isPresented: $renaming) { RenameSheet(name: self.$name) }
    }
  }
}

/// The sheet's content is a component: built each time the sheet shows, so its own state starts
/// afresh, and it follows its binding while shown.
@Component
final class RenameSheet: SingleChildElement {
  @Environment(\.dismiss) private var dismiss
  let name: Binding<String>
  @State var draft: String

  init(name: Binding<String>) {
    self.name = name
    self.draft = name.wrappedValue
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    VStack(alignment: .leading, spacing: 12) {
      TextField("Name", text: $draft)
      Button("Save") {
        self.name.wrappedValue = self.draft
        self.dismiss()
      }
    }
    .padding(20)
  }
}
// end-skill-example

// skill-example: menu
@Component
final class SortMenu: SingleChildElement {
  @State var sort: String = "Name"
  @State var reversed: Bool = false

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: 8) {
      Menu("Sort: " + self.sort) {
        MenuItem("Name", checked: self.sort == "Name") { self.sort = "Name" }
        MenuItem("Date", checked: self.sort == "Date") { self.sort = "Date" }
        MenuSeparator()
        MenuItem("Reverse Order", checked: self.reversed) { self.reversed.toggle() }
      }
      Text(self.reversed ? "Z to A" : "A to Z")
        .contextMenu {
          MenuItem("Reset") {
            self.sort = "Name"
            self.reversed = false
          }
        }
    }
  }
}
// end-skill-example

// skill-example: menu-list
@Component
final class RecentMenu: SingleChildElement {
  @State var opened: String = ""
  let files: [String]

  init(files: [String]) {
    self.files = files
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: 8) {
      Menu("Open Recent", items: self.recentItems)
      Text(self.opened.isEmpty ? "Nothing open" : self.opened)
        .contextMenu { self.recentItems() }
    }
  }

  /// One item per file, made each time a menu opens.
  func recentItems() -> [UIElement] {
    self.files.map { name in MenuItem(name) { self.opened = name } }
  }
}
// end-skill-example

// skill-example: element
/// A bar filled to a fraction: the smallest drawing element. Paint-only changes invalidate
/// `.render`; a size change would be `invalidateLayout(of:)`.
public final class Meter: UIRenderableElement {
  public private(set) var value: Float
  public private(set) var position: float2 = .zero
  public private(set) var size: float2 = .zero

  public init(_ value: Float) {
    self.value = value
    super.init()
  }

  /// The setter a `TypeSpec` would name (`ArgSpec(nil, "setValue")`): skips an unchanged value,
  /// and names the narrowest effect.
  public func setValue(_ value: Float, _ context: UIContext) {
    guard value != self.value else { return }
    self.value = value
    context.invalidate(.render)
  }

  public override func mount(_ context: UIContext) { context.registerRenderableView(self) }
  public override func unmount(_ context: UIContext) { context.unregisterRenderableView(self) }

  /// The width offered (120 when none is), always 6 tall.
  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    float2(proposal.width ?? 120, 6)
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.size = self.sizeThatFits(proposal)
    return self.size
  }

  public override func calcPosition(_ position: float2) { self.position = position }
  public override func getSize() -> float2 { self.size }
  public override var paintBounds: ClipRect? { ClipRect(position: self.position, size: self.size) }

  public override func render(_ renderer: Graphics2D, _ effect: EffectState) {
    guard effect.opacity > 0 else { return }
    let filled = float2(self.size.x * max(0, min(1, self.value)), self.size.y) * effect.scale
    var color = renderer.resolve(.accent)  // a role, resolved when drawn: right in light and dark
    color.w *= effect.opacity
    let origin = effect.apply(to: self.position) - renderer.size * 0.5 + filled * 0.5
    renderer.draw(square: Square(position: origin, size: filled, color: color))
  }
}
// end-skill-example

// skill-example: hand-built
/// A tree built by hand, outside a component: no macro lowers bindings or arms handlers here.
/// A control never changes its own value: it reports an edit and waits to be given the value
/// back. A `Binding` does both; with `TextField(_:text:onTextChange:)` the callback must call
/// the field's `setText` itself, or the field keeps its old text.
func makeNameForm(store: NameStore) -> UIElement {
  VStack(alignment: .leading, spacing: 8) {
    TextField("Name", text: Binding(get: { store.name }, set: { store.name = $0 }))
    Button("Save") { [weak store] in store?.save() }  // weak: nothing clears a hand-built handler
  }
}

final class NameStore {
  var name: String = ""
  private(set) var saved: [String] = []
  func save() { self.saved.append(self.name) }
}
// end-skill-example
