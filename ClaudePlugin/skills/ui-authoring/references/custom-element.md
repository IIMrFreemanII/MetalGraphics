# Writing an element class

The guide is `<MetalGraphics>/docs/CustomElements.md`, with a compiled drawing element (`Meter`) and a compiled
hand-built tree. This page is the checklist.

## When

- A component for the library, usable in any body: an element with a `TypeSpec`.
- Custom drawing: a `UIRenderableElement`.
- Not for an app's screen: that is a `@Component` (`references/component.md`).

## Checklist

1. **Base class.** A composite built from library elements: `SingleChildElement` with
   `applyContent(_:)` (as `ToggleChip`, `ListRow`). Drawing: `UIRenderableElement`, registered in
   `mount` and unregistered in `unmount` (as `Rectangle`).
2. **Layout.** `sizeThatFits` without side effects; `calcSize` stores the size and sizes children
   with `layoutSize`; `calcPosition` places them with `layoutPosition`. Report a tight
   `paintBounds`.
3. **Setters.** `set<Property>(_:_ context:animation:)`: skip an unchanged value, invalidate the
   narrowest kind (`.render` for paint, `invalidateLayout(of: self)` for size); animatable ones go
   through `context.animator.set` with a capture-free closure
   (`<MetalGraphics>/Sources/MetalGraphicsLib/RetainedModeUI/Core/UIElement+ReactiveSetters.swift`).
4. **A controlled value.** Report changes through `on<Property>Change`; never change the value
   on input. Offer a hand-built `Binding` initializer that writes back and calls the setter.
5. **Look.** Roles and hues resolved in `render`, sizes in a metrics enum: the design-system skill.
6. **Labels.** Text, a prompt, or `.help`, so automation finds it (`automation-first`).
7. **In a body.** A `TypeSpec` in `<MetalGraphics>/Sources/ReactiveUIMacrosPlugin/ElementCatalog.swift`: each
   argument's setter, `animatable`, a binding's `HandlerSpec`, callbacks, arity. A modifier is a
   `ModifierSpec`. App-local elements can't be added: hand-built trees only.
8. **Ship.** A story and its immediate counterpart (`ParityTests`), goldens light and dark, a
   line in `<MetalGraphics>/docs/DesignSystem.md` ▸ Components, `UIHarness` tests for size, states and redraws.
