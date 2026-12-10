# Recipes: where each task is already done

Each row: the task, the API, the doc, a working example to copy from, and its tests. Built from
the Demo's pages (`Sources/Demo/Demos.swift`) and the Storybook's stories; `SkillExamplesTests`
checks every path here exists.

| Task | API | Doc | Example | Tests |
|---|---|---|---|---|
| State and branches | `@State`, `if` | `docs/CompileTimeState.md` | `Sources/Demo/ConditionalDemo.swift` | `Tests/ReactiveUIMacrosTests/ComponentMacroTests.swift` |
| A list with mutation methods, rows with state | `VList(items:)`, `appendX` | `docs/CompileTimeState.md` | `Sources/Demo/ListDemo.swift` | `Tests/ReactiveUIMacrosTests/ListMacroTests.swift` |
| A list over a model's array | `@State` mirror, `__observers(named:)` | `docs/CompileTimeState.md` | `Sources/Editor/NavigatorPanel.swift` | `Tests/MetalGraphicsLibTests/SkillExamplesTests.swift` |
| State shared between windows | `@Model`, `@Bindable` | `docs/CompileTimeState.md` | `Sources/Demo/SharedStateWindow.swift`, `Sources/Demo/AppModel.swift` | `Tests/MetalGraphicsLibTests/ModelSyncTests.swift`, `Tests/DemoTests/SharedStateE2ETests.swift` |
| A form: fields, toggles, pickers, sections | `Form`, `Section`, `TextField`, `Picker` | `docs/DesignSystem.md` | `Sources/Demo/FormDemo.swift` | `Tests/DemoTests/FormDemoE2ETests.swift` |
| Sidebar and detail, a stack of pages | `NavigationSplitView`, `NavigationStack` | `docs/Navigation.md` | `Sources/Demo/NavigationDemo.swift`, `Sources/Demo/Demos.swift` | `Tests/MetalGraphicsLibTests/NavigationTests.swift` |
| Sheets, alerts, popovers, dialogs | `.sheet`, `.alert`, `.popover` | `docs/Modals.md` | `Sources/Demo/ModalDemo.swift` | `Tests/MetalGraphicsLibTests/ModalTests.swift`, `Tests/DemoTests/ModalsE2ETests.swift` |
| Docked, tabbed and floating panels | `DockArea`, `DockSpace` | `docs/Docking.md` | `Sources/Demo/DockingDemo.swift` | `Tests/MetalGraphicsLibTests/DockingTests.swift` |
| Animation and transitions | `withAnimation`, `.animation(_:value:)`, `.transition` | `docs/CompileTimeState.md` | `Sources/Demo/AnimationDemo.swift`, `Sources/Storybook/Stories/AnimationStories.swift` | `Tests/MetalGraphicsLibTests/AnimationTests.swift` |
| Keys and focus | `.focusable`, `.focused`, `.onKeyPress` | `docs/CompileTimeState.md` | `Sources/Demo/KeyboardDemo.swift` | `Tests/MetalGraphicsLibTests/InteractionTests.swift` |
| Pointer: hover, cursor, gestures | `.onHover`, `.pointerStyle`, `.onTap` | `docs/CompileTimeState.md` | `Sources/Demo/PointerDemo.swift` | `Tests/MetalGraphicsLibTests/PointerTests.swift` |
| Drag and drop | `.draggable`, `.dropDestination` | `docs/CompileTimeState.md` | `Sources/Demo/DragDropDemo.swift` | `Tests/MetalGraphicsLibTests/DragAndDropTests.swift` |
| Scrolling, lazy stacks | `ScrollView`, `LazyVStack(items:)` | `docs/CompileTimeState.md` | `Sources/Demo/ScrollDemo.swift` | `Tests/MetalGraphicsLibTests/InteractionTests.swift` |
| Layout: stacks, frames, grids | `VStack`, `.frame`, `Grid` | `docs/CompileTimeState.md` | `Sources/Demo/LayoutDemo.swift`, `Sources/Demo/GridsDemo.swift` | `Tests/MetalGraphicsLibTests/LayoutTests.swift` |
| A table | `Table` | `docs/DesignSystem.md` | `Sources/Demo/TableDemo.swift` | `Tests/MetalGraphicsLibTests/DesignComponentsTests.swift` |
| Styled text | `Text`, `+`, text modifiers | `docs/CompileTimeState.md` | `Sources/Demo/TextDemo.swift` | `Tests/MetalGraphicsLibTests/TextTests.swift` |
| Glass surfaces | `.glass(_:)` | `docs/DesignSystem.md` | `Sources/Demo/GlassDemo.swift` | `Tests/MetalGraphicsLibTests/GlassDamageTests.swift` |
| Vector shapes | `VectorCanvas`, `Path` | `docs/CompileTimeState.md` | `Sources/Demo/VectorDemo.swift`, `Sources/Demo/ShapesDemo.swift` | `Tests/MetalGraphicsLibTests/PointerTests.swift` |
| Code and markdown editors, a console | `TextEditor` | `docs/TextEditor.md` | `Sources/Demo/CodeEditorDemo.swift`, `Sources/Demo/MarkdownEditorDemo.swift`, `Sources/Demo/ConsoleDemo.swift` | `Tests/DemoTests/CodeEditorDemoE2ETests.swift` |
| Charts | `Chart { LineMark… }` | `docs/Charts.md` | `Sources/Storybook/Stories/ChartStories.swift` | `Tests/MetalGraphicsLibTests/Charts` |
| A new window, opened from a control | `RetainedScene`, `openWindow` | `docs/Threading.md` | `Sources/Demo/WindowsDemo.swift`, `Sources/Demo/AppScenes.swift` | `Tests/MetalGraphicsLibTests/HeadlessAppTests.swift`, `Tests/DemoTests/DemoAutomationTests.swift` |
| Testing rows that each have a "Delete" | `tap("Delete", in: "Milk")`; MCP `"within": "Milk"`; `.accessibilityLabel` on a control (not on a `ListRow`, F13: its title names it) | `docs/Automation.md` | `Tests/MetalGraphicsLibTests/HeadlessAppTests.swift` | `Tests/MetalGraphicsAutomationTests/HeadlessAutomationTests.swift` |
| An immediate region in a retained page | `ImmediateRegion` | `docs/ImmediateMode.md` | `Sources/Demo/ImmediateRegionDemo.swift` | `Tests/MetalGraphicsAutomationTests/ImmediateAutomationTests.swift` |
| Library components (rows, chips, menus, chrome) | `ListRow`, `ToggleChip`, `Menu`, … | `docs/DesignSystem.md` | `Sources/Storybook/Stories/ControlStories.swift`, `Sources/Storybook/Stories/ListFormStories.swift`, `Sources/Storybook/Stories/ChromeStories.swift` | `Tests/MetalGraphicsLibTests/DesignComponentsTests.swift` |
| An element class | `UIRenderableElement`, `TypeSpec` | `docs/CustomElements.md` | `Tests/MetalGraphicsLibTests/SkillExamples.swift` | `Tests/MetalGraphicsLibTests/SkillExamplesTests.swift` |
