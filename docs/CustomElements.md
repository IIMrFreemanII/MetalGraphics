# Writing an element

An element is a class in the retained tree: it sizes itself, places its children, draws, and
takes input. Apps write most UI as `@Component`s built from the library's elements
(`CompileTimeState.md`). Write an element when you need what a component cannot give:

- a reusable component for the library, usable in any `@Component` body: an element with a
  `TypeSpec` in `ElementCatalog.swift`, a story, and an immediate counterpart;
- custom drawing (a meter, a graph, a canvas);
- a hand-built tree outside any body: a scene's root, a page made by a function.

Read beside this: `Rectangle` (`RetainedModeUI/Renderable/Rectangle.swift`, a drawing leaf),
`ToggleChip` (`RetainedModeUI/Form/ToggleChip.swift`, a composite with a controlled value),
`ListRow` (`RetainedModeUI/Layout/ListRow.swift`, a composite with hover and a metrics enum),
and the setters in `RetainedModeUI/Core/UIElement+ReactiveSetters.swift`.

## The base classes

| Class | For |
|---|---|
| `LeafElement` | no children |
| `SingleChildElement` | one child, set with `applyContent(_:)`: a composite wraps the tree it builds from library elements |
| `MultiChildElement` | a container: stacks, grids |
| `UIRenderableElement` | an element that draws: it registers itself and implements `render(_:_:)` |

A composite (built from other elements) draws nothing itself and needs no registration. Most
library components are composites: `ToggleChip` is a `Button` in a `Background`, `ListRow` an
`HStack` in a hit view.

## The parts of an element

<!-- skill-example: element -->
```swift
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
```

- **Mounting.** A drawing element registers in `mount` and unregisters in `unmount`. Anything
  else to set up on mount goes in `onMount(_:)`/`onUnmount(_:)`.
- **Layout.** `sizeThatFits` answers a proposal without side effects; `calcSize` sizes the
  element (and its children, through `child.layoutSize(_:)`, never `calcSize`) and stores the
  result; `calcPosition` places it (children through `layoutPosition`). Layout is incremental:
  the performance skill §2 has the rules. What `sizeThatFits` answered is kept for later passes
  until the element is marked (`context.invalidateLayout(of: self)`, on it or inside it), sized
  or mounted again: a change to anything it reads says so, or the old answer stands.
- **Drawing.** `render` draws into `Graphics2D` with the effect (opacity, scale, offset) applied.
  Positions are top-left in points; shapes are centred, hence the `renderer.size * 0.5` shift.
  `paintBounds` lets the frame skip an element outside its clip: report it tight.
- **Colours and sizes.** Roles and palette hues only (`.accent`, `.hue(.orange)`), resolved in
  `render` with `renderer.resolve`, never stored resolved; sizes in a metrics enum
  (`ToggleChipMetrics`, `ListRowMetrics`). The design-system skill has the tokens.

## Setters

What a `@Component` body can change is a setter: `set<Property>(_ value, _ context, animation:)`.

- Skip an unchanged value when the setter can be hit repeatedly (hover, drag).
- Invalidate the narrowest kind: `.render` for paint, `context.invalidateLayout(of: self)` for
  this element's size, `.treeOrder` only when children are added or removed. Never `.all`.
- An animatable property goes through `context.animator.set(self, .key, from:to:animation:context)`
  with a capture-free closure (`UIElement+ReactiveSetters.swift` has the pattern), so the
  animation writes through the same setter.

## A controlled value

A control never changes its own value on input. It reports the change (`onIsOnChange`,
`onTextChange`) and waits to be given the new value through its setter (`setIsOn`, `setText`).
In a `@Component` body `$state` does both. In a hand-built tree, use the control's `Binding`
initializer, which does both; with the value-and-callback initializer the callback must call
the setter itself, or the control keeps its old value. `ToggleChip.init(_:isOn: Binding<Bool>)`
shows the pattern.

## Hand-built trees

<!-- skill-example: hand-built -->
```swift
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
```

- A handler in a hand-built tree keeps what it captures for as long as the element lives:
  capture weakly. `@Component` clears its handlers on unmount; nothing does that here.
- Initializers take plain values. Check a signature before writing it: `Inset` is
  `Inset(left:top:right:bottom:)`, `Inset(all:)` or `Inset(vertical:horizontal:)`, with no `leading:`; a `@UIElementBuilder` closure returns
  `[UIElement]`, and a parameter typed `UIElement` takes one element, not a builder's array. The
  Storybook's *Source* panel shows a working call for every component.
- A hand-built tree is not reactive: to change it, keep references to its elements and call
  their setters with the window's `UIContext`, or make it a component.

## Making it usable in a body

A `@Component` body holds only elements the macro knows (F4). For a library element:

1. Add a `TypeSpec` to `Sources/ReactiveUIMacrosPlugin/ElementCatalog.swift`: each argument's
   label and the setter it feeds (`ArgSpec("value", "setValue", animatable: true)`), a binding's
   change handler (`binding: HandlerSpec(property: "onIsOnChange", placeholder: "")`), a
   constructor callback (`ArgSpec.handler`), and its arity (`.leaf`, `.single`, `.multi`).
   `"ToggleChip"` and `"KindBadge"` are short examples.
2. A modifier is a `ModifierSpec` in the same file.
3. Add a story (`docs/Storybook.md`), its immediate counterpart and story
   (`docs/ImmediateStorybook.md`; `ParityTests` fail without them), goldens in light and dark,
   and a line in `docs/DesignSystem.md` ▸ Components.

An element in an app, not the library, cannot be added to the catalog: use it in hand-built
trees, or move it into the library.

## Tests

`SkillExamplesTests` runs the `Meter` and the hand-built form above. An element's own tests use
`UIHarness` (the ui-tests skill): its size, its states, a redraw count for a setter, and goldens.
