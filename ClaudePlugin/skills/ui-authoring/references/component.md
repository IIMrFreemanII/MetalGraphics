# `@Component` in depth

The full design is `<MetalGraphics>/docs/CompileTimeState.md`. This page is what writing one needs, with
examples compiled and run by `SkillExamplesTests` (`<MetalGraphics>/Tests/MetalGraphicsLibTests/SkillExamples.swift`).

## State, branches, bindings, handlers

<!-- skill-example: component -->
```swift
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
```

- `@State` needs a stored `var` with a written type. A write anywhere (a handler, a method, from
  outside) runs its update; an in-place edit (`self.count += 1`) too.
- An argument is copied into the update of every state it reads: `Text("Count: \(self.count)")`
  is rewritten on each write to `count`. Read state where it is used: a `let` copy in the body is
  F3, a helper method F1.
- An `if` has one condition; an `if let` a simple name. The untaken arm has no elements at all.
- `$state` is lowered at compile time into the value plus a write-back; a control never changes
  its own value (it reports, and the state's update gives the value back).
- Handlers capture plain `self`: they are armed on mount and cleared on unmount.
- `onMount(_:)` / `onUnmount(_:)` are your hooks; writing `mount`/`unmount` is F7.

## Lists

<!-- skill-example: list -->
```swift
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
```

- `items:` is a `@State` array written `self.<name>` (F10). Each `@State` array gets
  `append<Name>`, `insert<Name>(_:at:)`, `remove<Name>(at:)`, `remove<Name>(where:)`,
  `replace<Name>` and `move<Name>(fromOffsets:toOffset:)`: each touches one row. Assigning the
  whole array is correct too, O(n), and reuses rows by `id`.
- A row's element is kept by `id`, with its state, across reorders and whole assignments, so a
  row whose data changed under the same `id` is not rebuilt.
- A child gets rows by value and calls back (`onRemove:`); it does not see the parent's array.
- A list over a model's array: `<MetalGraphics>/docs/CompileTimeState.md` ▸ A list over a model's array.

## Presentations

<!-- skill-example: sheet -->
```swift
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
```

- A presentation's content is a handler: built when presented, so it may build a component. Put
  stateful content in one; an element written inline there is built once.
- `self.$name` passes a real `Binding` to the component; `$draft` inside its body is lowered.
- `.sheet(item: $selected)` needs a `@State` declared optional (F22). `<MetalGraphics>/docs/Modals.md` has
  alerts, confirmation dialogs, popovers and presentation windows.

## Menus

<!-- skill-example: menu -->
```swift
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
```

- `Menu(title) { … }` and `.contextMenu { … }`: the items closure is a handler, made afresh each
  time the menu opens, so its items read the state as it is then and their actions write it.
  It may build components of your own, as a presentation's content may.
- `MenuItem`, `MenuSeparator`, `MenuSectionHeader` and `Submenu(title) { … }` go inside;
  `<MetalGraphics>/docs/DesignSystem.md` ▸ Components has their looks.

Items made from a list, which a builder can't loop over: give the menu a method that returns them,
`items: self.recentItems` (or `.contextMenu(self.recentItems)`), or call it in the closure, which
takes an array of elements as it takes one:

<!-- skill-example: menu-list -->
```swift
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
```

Any handler takes a method the same way: `.onTapGesture(perform: self.open)`, `.onSubmit(self.save)`.

## Models

`@Model` classes hold state components and windows share; a component reads one through
`@Bindable let model: M` (a `let`, typed: F21), and binds `$model.property`. A write updates the
writer's window at once and the others on their next frame. Reads in closures and nested models
are not tracked. `<MetalGraphics>/docs/CompileTimeState.md` ▸ Shared models.

## Where a component can be built

A body holds only the library's elements (the keys of `ElementCatalog`). A component of your
own is built in a list's row closure, a presentation's content, a navigation destination, or
outside any body (a scene's root, a function making a page). `<MetalGraphics>/docs/CompileTimeState.md` ▸ Where a
component can be built.

## Compile errors

Each message ends with its code and a link to `<MetalGraphics>/docs/CompileTimeState.md#f<n>`.

| Code | Rejected | Write instead |
|---|---|---|
| F1 | A helper method in element position | Inline it, or a component built where code runs |
| F2 | `for`, `while`, `switch`, several conditions in one `if`, `if case` | `VList`/`HList`; `&&`; an expression over state |
| F3 | A local `let` in a body | Read the state where it is used |
| F4 | An element or modifier not in `ElementCatalog`; usually your own component in a body | Build it in a row, presentation or destination closure; or add a `TypeSpec` (`<MetalGraphics>/docs/CustomElements.md`) |
| F5 | `@State` on a `let`, a `static`, a computed property, or untyped | A stored, typed `var` (a fix-it adds `Bool`/`String`/`Int`) |
| F6 | `@Component` on a non-class, or a body without exactly one root | A class; wrap siblings in a stack |
| F7 | `mount`/`unmount` in a component; `__modelDidChange` beside a `@Bindable` model | `onMount`/`onUnmount`; a plain `let` model subscribed by hand |
| F8 | `self._name` in a body | `self.name` |
| F10 | A list's `items:` that is not a `@State` array, such as `self.model.items` | The array itself; a mirror for a model's |
| F11 | A method colliding with a generated mutation method | Rename yours |
| F12 | `.animation(_:value:)` without `value:`, or a `value:` reading no state | `value: self.state` |
| F13 | An in-place modifier (`.resizable`, `.buttonStyle`, …) on a wrapper | Call it on the element it styles, first |
| F14 | A binding argument that is not `$state`, `$state.member`, `$model.property` or `.constant(v)` | One of those |
| F15 | An operator other than `+` between texts, or a `+` of non-texts | `Text(…) + Text(…)` |
| F16 | A paragraph modifier on an operand of `+` | Apply it to the whole sum |
| F17 | A literal a text modifier can't take (`.lineLimit(0)`) | A value in range |
| F18 | *(warning)* A text style over a subtree with no `Text` | Move or drop it |
| F19 | A `for:` not written `<Type>.self` | `for: Route.self` |
| F20 | `@Model` on a non-class or `@MainActor` class; an untyped or observed property | A plain class, typed stored `var`s |
| F21 | `@Bindable` on a `var`, a `static`, or untyped | `@Bindable let model: M` |
| F22 | `.sheet(item:)` whose `item:` is not `$` of an optional `@State` | `@State var selected: Route? = nil`, `item: $selected` |
