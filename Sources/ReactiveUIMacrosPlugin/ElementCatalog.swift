import SwiftSyntax

// What the macro knows about the element library.
//
// A macro has no cross-file visibility: it cannot look up `Frame.size` to discover that changing
// it needs a re-layout. So the knowledge is split in two. *Shape* — which argument feeds which
// property — lives here. *Semantics* — whether that property invalidates layout or only render —
// lives in MetalGraphicsLib, in the `setX(_:_:)` methods this table names. Adding an element
// therefore means touching two places, and anything not listed here is a hard error (F4).

enum Arity {
  case leaf     // no children
  case single   // SingleChildElement: setChild(_:_:)
  case multi    // MultiChildElement: replaceChildren(_:_:)
}

/// One constructor argument, and the setter that updates it later (nil = not reactive).
///
/// `animatable` marks setters that also take `animation: UIAnimation?`. That is every setter
/// whose value can be interpolated (colours, sizes, insets, spacing, opacity, offset, a text's
/// color and size), and every setter that moves other elements when it changes layout (text,
/// alignment, axis): those snap their own value, but what the new layout moves slides there.
struct ArgSpec {
  let label: String?
  let setter: String?
  let animatable: Bool
  /// Set for a binding argument, `isOn: $wifi`: the control property that takes the write-back
  /// closure. The argument is lowered at compile time into its two directions — the value
  /// `self.wifi`, bound to `setter` like any argument, and `{ self.wifi = $0 }`, armed into this
  /// property on mount. Only `$state[.member…]` and `.constant(v)` can be lowered (F14).
  let binding: HandlerSpec?
  /// Set for a callback argument, `Button("OK") { … }`: armed on mount and cleared on unmount like
  /// a handler modifier, instead of being copied into the constructor where it would capture
  /// `self` for good. The argument (or the trailing closure) is dropped from the constructor, so
  /// its parameter must be optional.
  let handler: HandlerSpec?

  init(
    _ label: String?, _ setter: String?, animatable: Bool = false,
    binding: HandlerSpec? = nil, handler: HandlerSpec? = nil
  ) {
    self.label = label
    self.setter = setter
    self.animatable = animatable
    self.binding = binding
    self.handler = handler
  }
}

struct TypeSpec {
  let name: String
  let args: [ArgSpec]
  let arity: Arity
  /// The type to give the node field. Generic elements use a non-generic superclass, since
  /// the macro cannot infer a generic argument from syntax alone — and the reactive
  /// properties live on that superclass anyway.
  let fieldType: String
  /// False for the lists, whose trailing closure is a row factory rather than content.
  let takesContent: Bool
  /// The label of an argument whose element type specialises this element's node field, e.g.
  /// `items` on `VList`, giving a field typed `VList<DemoItem>`.
  ///
  /// This also makes the argument load-bearing beyond its own value: `@Component` will only
  /// accept a direct `@State` array reference here (F10), because the incremental
  /// `insertRow`/`removeRow` path assumes the list's children are index-for-index with that
  /// array. Binding this argument to a computed expression would break that silently.
  let genericOverItemsOf: String?
  /// Content closures besides the constructor's own, by label, and the method each is applied
  /// through: `Section { … } header: { … }` has `["header": "replaceHeader", …]`. Written
  /// trailing or as a labeled argument, each is parsed like content and never emitted.
  let namedContents: [String: String]
  /// Argument labels whose presence makes the trailing closure content rather than the callback:
  /// `NavigationLink(value: r) { Text("Go") }` has its label there, `NavigationLink("Go") { … }`
  /// its destination.
  let trailingContentWith: Set<String>

  init(
    name: String, args: [ArgSpec], arity: Arity,
    fieldType: String? = nil, takesContent: Bool = true, genericOverItemsOf: String? = nil,
    namedContents: [String: String] = [:], trailingContentWith: Set<String> = []
  ) {
    self.name = name
    self.args = args
    self.arity = arity
    self.fieldType = fieldType ?? name
    self.takesContent = takesContent
    self.genericOverItemsOf = genericOverItemsOf
    self.namedContents = namedContents
    self.trailingContentWith = trailingContentWith
  }

  func spec(forLabel label: String?, position: Int) -> ArgSpec? {
    if let label { return args.first { $0.label == label } }
    return position < args.count ? args[position] : nil
  }
}

/// How a modifier's arguments combine into the single value its setter takes.
enum ArgCombine {
  case identity           // one argument, passed through
  case float2             // two arguments -> float2(a, b)
  case labeled(String)    // only the argument with this label; the others are built once
  case construct(String)  // every argument, in order, into this initializer: `Inset(edges, length)`
}

/// A modifier from UIElement+Modifiers.swift. These wrap the receiver in a new element.
/// Generated code calls the modifier itself rather than the wrapper's constructor, which keeps
/// it to public API and preserves the declarative chain's exact semantics.
/// A modifier whose argument is a stored callback rather than a value.
///
/// The closure is not emitted inline the way a value argument is. It captures `self` strongly, so
/// leaving it on the element would make the component reach itself; instead the macro assigns it
/// to `property` on mount and clears it on unmount. `placeholder` is what the chain is built with
/// in the meantime — an empty closure of the right arity, since the modifier has to be called with
/// something to produce the element at all.
struct HandlerSpec {
  let property: String
  let placeholder: String
  /// Wraps the closure when it is assigned, for a property that takes more than one closure
  /// shape: `KeyPressElement.adapt` fits `.onKeyPress`'s zero-argument handlers to its `action`.
  let adapter: String?
  /// The argument label it is written with. Nil for a modifier's main handler, which is its
  /// trailing closure, its `action:` closure, or else its first closure; set for the others,
  /// which are found by label, as an argument or a further trailing closure: `isTargeted:`.
  let label: String?
  /// The handler is the modifier's first unlabelled argument, whatever expression it is, not a
  /// closure: `.gesture(DragGesture().onChanged { … })`, whose closures capture `self` as a
  /// handler's do. The chain is built with `placeholder` as the whole argument list instead.
  let isArgument: Bool

  init(property: String, placeholder: String, adapter: String? = nil, label: String? = nil, isArgument: Bool = false) {
    self.property = property
    self.placeholder = placeholder
    self.adapter = adapter
    self.label = label
    self.isArgument = isArgument
  }
}

/// Where a modifier call writes its main handler.
enum MainHandlerSite: Equatable {
  /// `.onTap { … }`
  case trailing
  /// The argument at this index: `perform: self.tap`, `action: { … }`, `.contextMenu(self.items)`.
  case argument(Int)
}

extension ModifierSpec {
  /// Where `call` writes this modifier's main handler, or nil when it writes none (or `nil`): its
  /// trailing closure; the argument with the handler's label, a closure or a reference; else its
  /// first closure; else, for a modifier whose one argument is its handler, that argument, a
  /// closure or a reference (`.contextMenu(self.menuEntries)`, `.onSubmit(self.save)`). The body
  /// parser arms what it finds there and the code generator builds the chain without it, so both
  /// go by this.
  func mainHandlerSite(_ call: FunctionCallExprSyntax) -> MainHandlerSite? {
    guard let handler = self.handler, !handler.isArgument else { return nil }
    if call.trailingClosure != nil { return .trailing }
    let arguments = Array(call.arguments)
    let main = handler.label ?? "action"
    if let index = arguments.firstIndex(where: { $0.label?.text == main }) {
      return arguments[index].expression.is(NilLiteralExprSyntax.self) ? nil : .argument(index)
    }
    let others = Set(self.labeledHandlers.compactMap(\.label))
    if let index = arguments.firstIndex(where: {
      !others.contains($0.label?.text ?? "") && $0.expression.is(ClosureExprSyntax.self)
    }) {
      return .argument(index)
    }
    if self.labels == [nil], arguments.count == 1, arguments[0].label == nil,
       !arguments[0].expression.is(NilLiteralExprSyntax.self)
    {
      return .argument(0)
    }
    return nil
  }
}

struct ModifierSpec {
  let name: String
  let labels: [String?]
  let produces: String
  let setter: String?
  let combine: ArgCombine
  /// Set for `onTap`/`onHover`. Mutually exclusive with `setter`: a handler has no reactive value.
  let handler: HandlerSpec?
  /// Handlers besides `handler`, each found by its label: `.dropDestination`'s `isTargeted:`.
  /// Left out of the chain, where the modifier's default stands in until they are armed.
  let labeledHandlers: [HandlerSpec]
  /// The setter takes `animation: UIAnimation?`. See `ArgSpec.animatable`.
  let animatable: Bool
  /// `.animation(_:value:)`: not an element but a scope marker. It produces no link; the parser
  /// records an `AnimationScope` instead.
  let isScope: Bool
  /// Set for modifiers that wrap nothing: they set a property of the element they are called on,
  /// which must be one of these types (F13), and return it. `.font` on `Text`, `.foregroundColor`
  /// on `Text` and `Image`, `.resizable` and the other image modifiers on `Image`.
  ///
  /// Still a link of its own, with its own field — holding the same element as the receiver's,
  /// and typed as the receiver — so everything positional, like which `.animation` scope covers
  /// it, works as for any link.
  let inPlaceOn: Set<String>?
  /// With `inPlaceOn`: called on anything else, the modifier wraps it in `produces` as usual
  /// instead of being an error. `.offset`, `.opacity` and the handlers set a vector shape's own
  /// property, and wrap every other element.
  let wrapsOtherwise: Bool
  /// Binds each argument to a setter of its own, found by label, instead of combining them into
  /// one value for `setter`: `.stroke(color, lineWidth:)` updates the color and the width apart.
  let argSetters: [ArgSpec]?
  /// Sets a property every element has, and returns the element it is called on, whatever it
  /// is: `.layoutPriority`. Like `inPlaceOn`, but with no type to check.
  let inPlaceOnAny: Bool
  /// Among overloads, this one is only picked when called with exactly `labels`, not a subset.
  let exactLabels: Bool
  /// Its trailing or `content:` closure is content, parsed like a container's and applied with
  /// the element's `replaceContent`: `.overlay { … }`.
  let takesContent: Bool
  /// The label of a `T.self` argument that specialises `produces`, e.g. `for` on
  /// `.onGeometryChange(for: float2.self, …)`, giving a field typed
  /// `GeometryChangeElement<float2>`.
  let genericOverTypeOf: String?
  /// The label `takesContent`'s closure may be written with instead of trailing: `.draggable(x,
  /// preview: { … })`.
  let contentLabel: String
  /// The label of a binding argument whose `@State`, declared optional, specialises `produces`:
  /// `item` on `.sheet(item: $selected)` with `@State var selected: Route?` gives a field typed
  /// `ItemPresentationElement<Route>` (F22).
  let genericOverBindingOf: String?

  init(
    name: String, labels: [String?], produces: String,
    setter: String?, combine: ArgCombine, handler: HandlerSpec? = nil,
    animatable: Bool = false, isScope: Bool = false, inPlaceOn: Set<String>? = nil,
    wrapsOtherwise: Bool = false, argSetters: [ArgSpec]? = nil, inPlaceOnAny: Bool = false,
    exactLabels: Bool = false, takesContent: Bool = false, genericOverTypeOf: String? = nil,
    labeledHandlers: [HandlerSpec] = [], contentLabel: String = "content",
    genericOverBindingOf: String? = nil
  ) {
    self.name = name
    self.labels = labels
    self.produces = produces
    self.setter = setter
    self.combine = combine
    self.handler = handler
    self.animatable = animatable
    self.isScope = isScope
    self.inPlaceOn = inPlaceOn
    self.wrapsOtherwise = wrapsOtherwise
    self.argSetters = argSetters
    self.inPlaceOnAny = inPlaceOnAny
    self.exactLabels = exactLabels
    self.takesContent = takesContent
    self.genericOverTypeOf = genericOverTypeOf
    self.labeledHandlers = labeledHandlers
    self.contentLabel = contentLabel
    self.genericOverBindingOf = genericOverBindingOf
  }

  /// Every closure label a handler of this modifier is written with, the main one's included.
  var handlerLabels: Set<String> {
    Set(([self.handler?.label ?? "action"]) + self.labeledHandlers.compactMap(\.label))
  }

  /// Whether a call with these argument labels, in order, is this overload.
  func accepts(_ labels: [String?]) -> Bool {
    self.exactLabels ? labels == self.labels : labels.allSatisfy { self.labels.contains($0) }
  }
}

enum ElementCatalog {
  /// The shapes a `VectorCanvas` draws.
  static let vectorShapes: Set<String> = ["Circle", "Ellipse", "RoundedRectangle", "Capsule", "Path"]

  static let types: [String: TypeSpec] = [
    "Rectangle": TypeSpec(name: "Rectangle", args: [ArgSpec(nil, "setColor", animatable: true)], arity: .single),
    "Background": TypeSpec(name: "Background", args: [ArgSpec(nil, "setColor", animatable: true)], arity: .single),
    "Frame": TypeSpec(
      name: "Frame",
      args: [ArgSpec(nil, "setSize", animatable: true), ArgSpec(nil, "setAlignment", animatable: true)],
      arity: .single
    ),
    "Padding": TypeSpec(name: "Padding", args: [ArgSpec(nil, "setInset", animatable: true)], arity: .single),
    "VStack": TypeSpec(
      name: "VStack",
      args: [ArgSpec("alignment", "setAlignment", animatable: true), ArgSpec("spacing", "setSpacing", animatable: true)],
      arity: .multi
    ),
    "ZStack": TypeSpec(
      name: "ZStack", args: [ArgSpec("alignment", "setAlignment", animatable: true)], arity: .multi
    ),
    "Grid": TypeSpec(
      name: "Grid",
      args: [ArgSpec("alignment", "setAlignment", animatable: true),
             ArgSpec("horizontalSpacing", "setHorizontalSpacing", animatable: true),
             ArgSpec("verticalSpacing", "setVerticalSpacing", animatable: true)],
      arity: .multi
    ),
    "GridRow": TypeSpec(name: "GridRow", args: [ArgSpec("alignment", "setAlignment", animatable: true)], arity: .multi),
    "LazyVGrid": TypeSpec(
      name: "LazyVGrid",
      args: [ArgSpec("columns", "setItems", animatable: true), ArgSpec("alignment", "setAlignment", animatable: true),
             ArgSpec("spacing", "setSpacing", animatable: true)],
      arity: .multi
    ),
    "LazyHGrid": TypeSpec(
      name: "LazyHGrid",
      args: [ArgSpec("rows", "setItems", animatable: true), ArgSpec("alignment", "setAlignment", animatable: true),
             ArgSpec("spacing", "setSpacing", animatable: true)],
      arity: .multi
    ),
    "ViewThatFits": TypeSpec(name: "ViewThatFits", args: [ArgSpec("in", "setAxes", animatable: true)], arity: .multi),
    // Keeps its children when the layout changes; with an animation they slide.
    "LayoutView": TypeSpec(name: "LayoutView", args: [ArgSpec(nil, "setLayout", animatable: true)], arity: .multi),
    "HStack": TypeSpec(
      name: "HStack",
      args: [ArgSpec("alignment", "setAlignment", animatable: true), ArgSpec("spacing", "setSpacing", animatable: true)],
      arity: .multi
    ),
    // Chips and tags: left to right, wrapping onto the next line.
    "WrapStack": TypeSpec(
      name: "WrapStack",
      args: [ArgSpec("alignment", "setAlignment", animatable: true), ArgSpec("spacing", "setSpacing", animatable: true),
             ArgSpec("lineSpacing", "setLineSpacing", animatable: true)],
      arity: .multi
    ),
    "ExpandedFrame": TypeSpec(
      name: "ExpandedFrame",
      args: [ArgSpec("axis", "setAxis", animatable: true), ArgSpec("alignment", "setAlignment", animatable: true)],
      arity: .single
    ),
    // The lists own their own children, so from the macro's side they are leaves. `onCreate`
    // is opaque: it is copied verbatim and never scanned, exactly like an event handler.
    "VList": TypeSpec(
      name: "VList",
      args: [ArgSpec("alignment", "setAlignment"), ArgSpec("spacing", "setSpacing", animatable: true),
             ArgSpec("items", "setItems"), ArgSpec("onCreate", nil)],
      arity: .leaf, takesContent: false, genericOverItemsOf: "items"
    ),
    "HList": TypeSpec(
      name: "HList",
      args: [ArgSpec("alignment", "setAlignment"), ArgSpec("spacing", "setSpacing", animatable: true),
             ArgSpec("items", "setItems"), ArgSpec("onCreate", nil)],
      arity: .leaf, takesContent: false, genericOverItemsOf: "items"
    ),
    // Like the lists: rows come from `items` through `onCreate`, built only near what shows.
    "LazyVStack": TypeSpec(
      name: "LazyVStack",
      args: [ArgSpec("alignment", "setAlignment"), ArgSpec("spacing", "setSpacing", animatable: true),
             ArgSpec("items", "setItems"), ArgSpec("onCreate", nil)],
      arity: .leaf, takesContent: false, genericOverItemsOf: "items"
    ),
    // A chat's rows over a lazy stack, pinned to the bottom: rows from `items` like a list's.
    "ChatTranscript": TypeSpec(
      name: "ChatTranscript",
      args: [ArgSpec(nil, "setLabel"), ArgSpec("items", "setItems"), ArgSpec("spacing", nil), ArgSpec("textSelection", nil),
             ArgSpec("onCreate", nil)],
      arity: .leaf, takesContent: false, genericOverItemsOf: "items"
    ),
    "LazyHStack": TypeSpec(
      name: "LazyHStack",
      args: [ArgSpec("alignment", "setAlignment"), ArgSpec("spacing", "setSpacing", animatable: true),
             ArgSpec("items", "setItems"), ArgSpec("onCreate", nil)],
      arity: .leaf, takesContent: false, genericOverItemsOf: "items"
    ),
    // A lazy list with columns. The trailing closure is its columns, opaque like `onCreate`;
    // selection and sort order are values in, callbacks out.
    "Table": TypeSpec(
      name: "Table",
      args: [ArgSpec("items", "setItems"), ArgSpec("selection", "setSelection"),
             ArgSpec("sortOrder", "setSortOrder"), ArgSpec("onSelectionChange", nil),
             ArgSpec("onSortOrderChange", nil), ArgSpec("columns", nil)],
      arity: .leaf, takesContent: false, genericOverItemsOf: "items"
    ),
    "ScrollView": TypeSpec(
      name: "ScrollView",
      args: [ArgSpec(nil, "setAxes", animatable: true), ArgSpec("showsIndicators", "setShowsIndicators")],
      arity: .single
    ),
    // `Text(value, format:)` and `Text(date, style:)` reformat a new value the way they were
    // made to; the format and style themselves are constant.
    "Text": TypeSpec(
      name: "Text",
      args: [ArgSpec(nil, "setText", animatable: true), ArgSpec("verbatim", "setText", animatable: true),
             ArgSpec("format", nil), ArgSpec("style", nil)],
      arity: .leaf
    ),
    "Image": TypeSpec(
      name: "Image",
      args: [ArgSpec(nil, "setName", animatable: true), ArgSpec("bundle", nil),
             ArgSpec("nsImage", "setNSImage", animatable: true), ArgSpec("svg", "setSVG", animatable: true),
             ArgSpec("icon", "setIcon", animatable: true)],
      arity: .leaf
    ),
    "AnimatedIcon": TypeSpec(
      name: "AnimatedIcon",
      args: [ArgSpec(nil, "setGlyph", animatable: true), ArgSpec("trigger", "setTrigger", animatable: true),
             ArgSpec("active", "setActive", animatable: true), ArgSpec("loop", "setLoop", animatable: true),
             ArgSpec("mount", nil)],
      arity: .leaf
    ),
    "VectorCanvas": TypeSpec(
      name: "VectorCanvas", args: [ArgSpec("width", nil), ArgSpec("height", nil)], arity: .multi
    ),
    "Circle": TypeSpec(
      name: "Circle",
      args: [ArgSpec("center", "setCenter", animatable: true), ArgSpec("radius", "setRadius", animatable: true)],
      arity: .leaf
    ),
    "Ellipse": TypeSpec(
      name: "Ellipse",
      args: [ArgSpec("center", "setCenter", animatable: true), ArgSpec("radii", "setRadii", animatable: true)],
      arity: .leaf
    ),
    "RoundedRectangle": TypeSpec(
      name: "RoundedRectangle",
      args: [ArgSpec("origin", "setOrigin", animatable: true), ArgSpec("size", "setSize", animatable: true),
             ArgSpec("cornerRadius", "setCornerRadius", animatable: true)],
      arity: .leaf
    ),
    "Capsule": TypeSpec(
      name: "Capsule",
      args: [ArgSpec("origin", "setOrigin", animatable: true), ArgSpec("size", "setSize", animatable: true)],
      arity: .leaf
    ),
    // A trailing builder closure is opaque and stays in the constructor: `takesContent` is false.
    "Path": TypeSpec(
      name: "Path",
      args: [ArgSpec(nil, "setValue", animatable: true), ArgSpec("d", "setD", animatable: true)],
      arity: .leaf, takesContent: false
    ),
    "Divider": TypeSpec(name: "Divider", args: [ArgSpec("color", nil), ArgSpec("thickness", nil)], arity: .leaf),
    // Its space and host are its for life; what it shows comes from the space, not the body.
    "DockArea": TypeSpec(name: "DockArea", args: [ArgSpec(nil, nil), ArgSpec("host", nil)], arity: .leaf),
    "Spacer": TypeSpec(name: "Spacer", args: [ArgSpec("minLength", "setMinLength", animatable: true)], arity: .leaf),
    "FlexFrame": TypeSpec(name: "FlexFrame", args: flexFrameArgs, arity: .single),
    "EmptyElement": TypeSpec(name: "EmptyElement", args: [], arity: .leaf),

    // Forms. The containers and the controls that take content own an internal tree, so their
    // content goes through their own `replaceChildren` (arity `.multi`), never `setChild`, which
    // would replace that tree.
    "Form": TypeSpec(name: "Form", args: [], arity: .multi),
    "Section": TypeSpec(
      name: "Section",
      args: [ArgSpec(nil, "setHeader", animatable: true), ArgSpec("footer", "setFooter", animatable: true)],
      arity: .multi, namedContents: ["header": "replaceHeader", "footer": "replaceFooter"]
    ),
    "LabeledContent": TypeSpec(
      name: "LabeledContent",
      args: [ArgSpec(nil, "setLabel", animatable: true), ArgSpec("value", "setValue", animatable: true)],
      arity: .multi
    ),
    "Toggle": TypeSpec(
      name: "Toggle",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("isOn", "setIsOn", animatable: true, binding: HandlerSpec(property: "onIsOnChange", placeholder: "")),
             ArgSpec("size", nil)],
      arity: .leaf
    ),
    // As in SwiftUI, the trailing closure is the action unless `action:` was passed, and then it
    // is the label: `Button("OK") { … }`, `Button { … } label: { … }`, `Button(action: f) { … }`.
    // The label goes through the button's own `replaceChildren`.
    "Button": TypeSpec(
      name: "Button",
      args: [ArgSpec(nil, "setTitle", animatable: true), ArgSpec("role", nil),
             ArgSpec("action", nil, handler: HandlerSpec(property: "action", placeholder: ""))],
      arity: .multi, namedContents: ["label": "replaceChildren"]
    ),
    // A sidebar, tree or list row: selected state is reactive, its shape constant.
    "ListRow": TypeSpec(
      name: "ListRow",
      // The label comes first, unlabelled: `ListRow(message, subtitle: …)`. A row of content only
      // has no unlabelled argument, so nothing binds to `setLabel` there.
      args: [ArgSpec(nil, "setLabel", animatable: true), ArgSpec("subtitle", "setSubtitle", animatable: true),
             ArgSpec("detail", "setDetail", animatable: true), ArgSpec("status", "setStatus", animatable: true),
             ArgSpec("selected", "setSelected", animatable: true), ArgSpec("selectionStyle", nil),
             ArgSpec("height", nil), ArgSpec("margin", nil), ArgSpec("indent", nil), ArgSpec("spacing", nil),
             ArgSpec("action", nil, handler: HandlerSpec(property: "action", placeholder: ""))],
      arity: .multi
    ),
    // The design system's small pieces, as the web mirror has them.
    "Tooltip": TypeSpec(name: "Tooltip", args: [ArgSpec(nil, "setText", animatable: true), ArgSpec("multiline", nil)], arity: .leaf),
    "TimelineRuler": TypeSpec(
      name: "TimelineRuler",
      args: [ArgSpec("position", "setPosition"), ArgSpec("last", "setLast"), ArgSpec("step", nil), ArgSpec("major", "setMajor"),
             ArgSpec("marks", "setMarks"), ArgSpec("tint", nil),
             ArgSpec("onSeek", nil, handler: HandlerSpec(property: "onSeek", placeholder: "_ in"))],
      arity: .leaf
    ),
    "ToggleChip": TypeSpec(
      name: "ToggleChip",
      args: [ArgSpec(nil, "setTitle", animatable: true),
             ArgSpec("isOn", "setIsOn", animatable: true, binding: HandlerSpec(property: "onIsOnChange", placeholder: ""))],
      arity: .leaf
    ),
    // The chat components: an agent's transcript, its approvals and the composer.
    "ChatMessage": TypeSpec(
      name: "ChatMessage",
      args: [ArgSpec("role", nil), ArgSpec("title", "setTitle"), ArgSpec("detail", "setDetail"),
             ArgSpec("isStreaming", "setStreaming")],
      arity: .multi, namedContents: ["actions": "replaceActions"]
    ),
    "MarkdownText": TypeSpec(name: "MarkdownText", args: [ArgSpec(nil, "setMarkdown")], arity: .leaf),
    "ThinkingBlock": TypeSpec(
      name: "ThinkingBlock",
      args: [ArgSpec("text", "setText"), ArgSpec("isStreaming", nil), ArgSpec("summary", nil)],
      arity: .leaf
    ),
    "ToolCallCard": TypeSpec(
      name: "ToolCallCard",
      args: [ArgSpec("name", nil), ArgSpec("summary", "setSummary"), ArgSpec("status", "setStatus")],
      arity: .leaf
    ),
    "PlanChecklist": TypeSpec(
      name: "PlanChecklist",
      args: [ArgSpec("title", "setTitle"), ArgSpec("items", "setItems")],
      arity: .leaf
    ),
    "DiffView": TypeSpec(
      name: "DiffView",
      args: [ArgSpec("title", "setTitle"), ArgSpec("lines", "setLines"), ArgSpec("maxVisibleLines", nil)],
      arity: .leaf
    ),
    "ApprovalCard": TypeSpec(
      name: "ApprovalCard",
      args: [ArgSpec("title", "setTitle"), ArgSpec("detail", "setDetail"),
             ArgSpec("onDecision", nil, handler: HandlerSpec(property: "onDecision", placeholder: ""))],
      arity: .leaf
    ),
    "ChoiceCard": TypeSpec(
      name: "ChoiceCard",
      args: [ArgSpec("question", "setQuestion"), ArgSpec("options", "setOptions"), ArgSpec("allowOther", nil), ArgSpec("multiSelect", nil),
             ArgSpec("onSubmit", nil, handler: HandlerSpec(property: "onSubmit", placeholder: ""))],
      arity: .leaf
    ),
    "ChatComposer": TypeSpec(
      name: "ChatComposer",
      args: [ArgSpec("editor", nil), ArgSpec("accessories", "setAccessories"),
             ArgSpec("onSend", nil, handler: HandlerSpec(property: "onSend", placeholder: "")),
             ArgSpec("onStop", nil, handler: HandlerSpec(property: "onStop", placeholder: ""))],
      arity: .leaf
    ),
    "ReferenceChip": TypeSpec(
      name: "ReferenceChip",
      args: [ArgSpec("letter", nil), ArgSpec("hue", nil), ArgSpec("label", "setLabel"), ArgSpec("state", "setState")],
      arity: .leaf
    ),
    "MentionPopup": TypeSpec(
      name: "MentionPopup",
      args: [ArgSpec("items", "setItems"),
             ArgSpec("onChoose", nil, handler: HandlerSpec(property: "onChoose", placeholder: ""))],
      arity: .leaf
    ),
    "StatusBar": TypeSpec(
      name: "StatusBar",
      args: [ArgSpec("position", "setPosition", animatable: true), ArgSpec("problem", "setProblem", animatable: true),
             ArgSpec("file", "setFile", animatable: true)],
      arity: .leaf
    ),
    // The editor's find bar: controlled, each option a binding, each button a handler.
    "FindBar": TypeSpec(
      name: "FindBar",
      args: [ArgSpec("query", "setQuery", animatable: true, binding: HandlerSpec(property: "onQueryChange", placeholder: "")),
             ArgSpec("replacement", "setReplacement", animatable: true,
                     binding: HandlerSpec(property: "onReplacementChange", placeholder: "")),
             ArgSpec("count", "setCount", animatable: true),
             ArgSpec("caseSensitive", "setCaseSensitive", animatable: true,
                     binding: HandlerSpec(property: "onCaseSensitiveChange", placeholder: "")),
             ArgSpec("wholeWord", "setWholeWord", animatable: true,
                     binding: HandlerSpec(property: "onWholeWordChange", placeholder: "")),
             ArgSpec("regex", "setRegex", animatable: true, binding: HandlerSpec(property: "onRegexChange", placeholder: "")),
             ArgSpec("showReplace", "setShowReplace", animatable: true),
             ArgSpec("focused", "setFocused", animatable: true),
             ArgSpec("onNext", nil, handler: HandlerSpec(property: "onNext", placeholder: "")),
             ArgSpec("onPrevious", nil, handler: HandlerSpec(property: "onPrevious", placeholder: "")),
             ArgSpec("onReplace", nil, handler: HandlerSpec(property: "onReplace", placeholder: "")),
             ArgSpec("onReplaceAll", nil, handler: HandlerSpec(property: "onReplaceAll", placeholder: "")),
             ArgSpec("onDone", nil, handler: HandlerSpec(property: "onDone", placeholder: ""))],
      arity: .leaf
    ),
    "CompletionList": TypeSpec(
      name: "CompletionList",
      args: [ArgSpec("items", "setItems", animatable: true), ArgSpec("footer", "setFooter", animatable: true),
             ArgSpec("onPick", nil, handler: HandlerSpec(property: "onPick", placeholder: ""))],
      arity: .leaf
    ),
    // With `onColorChange` it is a control that opens the colour panel; `label` names it for
    // automation. `onEditingChanged` is a property of the element, set in code.
    "ColorWell": TypeSpec(
      name: "ColorWell",
      args: [ArgSpec(nil, "setColor", animatable: true), ArgSpec("supportsOpacity", nil), ArgSpec("label", "setLabel"),
             ArgSpec("onColorChange", nil, handler: HandlerSpec(property: "onColorChange", placeholder: ""))],
      arity: .leaf
    ),
    // A node card of a graph editor; the content is one value, replaced whole.
    "NodeCard": TypeSpec(name: "NodeCard", args: [ArgSpec(nil, "setContent")], arity: .leaf),
    // A controlled graph canvas: nodes and links in, edits out through `onEdit`; the selection and
    // viewport are bindings it writes as the user changes them; `menu` builds a right click's items.
    "NodeGraph": TypeSpec(
      name: "NodeGraph",
      args: [ArgSpec(nil, "setLabel"), ArgSpec("nodes", "setNodes"), ArgSpec("links", "setLinks"),
             ArgSpec("groups", "setGroups"),
             ArgSpec("selection", "setSelection", binding: HandlerSpec(property: "onSelectionChange", placeholder: "")),
             ArgSpec("viewport", "setViewport", binding: HandlerSpec(property: "onViewportChange", placeholder: "")),
             ArgSpec("wireStyle", "setWireStyle"), ArgSpec("minimap", "setShowsMinimap"),
             ArgSpec("hiddenWireTypes", "setHiddenWireTypes"),
             ArgSpec("grid", "setGrid"), ArgSpec("snaps", "setSnapsToGrid"),
             ArgSpec("onEdit", nil, handler: HandlerSpec(property: "onEdit", placeholder: "")),
             ArgSpec("menu", nil, handler: HandlerSpec(property: "menu", placeholder: ""))],
      arity: .leaf
    ),
    "ImageViewer": TypeSpec(
      name: "ImageViewer",
      args: [ArgSpec(nil, "setLabel"), ArgSpec("image", "setImage"), ArgSpec("compare", "setCompare"),
             ArgSpec("difference", "setDifference"), ArgSpec("mode", "setMode"),
             ArgSpec("zoom", "setZoom", binding: HandlerSpec(property: "onZoomChange", placeholder: "")),
             ArgSpec("split", "setSplit", binding: HandlerSpec(property: "onSplitChange", placeholder: "")),
             ArgSpec("onBackgroundTap", nil, handler: HandlerSpec(property: "onBackgroundTap", placeholder: ""))],
      arity: .leaf
    ),
    "MaskPainter": TypeSpec(
      name: "MaskPainter",
      args: [ArgSpec(nil, "setLabel"), ArgSpec("image", "setImage"), ArgSpec("strokes", "setStrokes"),
             ArgSpec("base", "setBase"), ArgSpec("brush", "setBrush"), ArgSpec("erasing", "setErasing"),
             ArgSpec("onStroke", nil, handler: HandlerSpec(property: "onStroke", placeholder: ""))],
      arity: .leaf
    ),
    "MediaPlayer": TypeSpec(
      name: "MediaPlayer",
      args: [ArgSpec(nil, "setLabel"), ArgSpec("url", "setURL"), ArgSpec("kind", nil), ArgSpec("autoplay", nil),
             ArgSpec("muted", "setMuted")],
      arity: .leaf
    ),
    "Waveform": TypeSpec(
      name: "Waveform",
      args: [ArgSpec("peaks", "setPeaks"), ArgSpec("progress", "setProgress"),
             ArgSpec("onSeek", nil, handler: HandlerSpec(property: "onSeek", placeholder: ""))],
      arity: .leaf
    ),
    "SpectrumView": TypeSpec(
      name: "SpectrumView",
      args: [ArgSpec(nil, "setLabel"), ArgSpec(nil, "setStore"), ArgSpec("placeholder", "setPlaceholder")],
      arity: .leaf
    ),
    "ColorPickerPanel": TypeSpec(
      name: "ColorPickerPanel",
      args: [ArgSpec("selection", "setSelection", animatable: true), ArgSpec("supportsOpacity", nil),
             ArgSpec("onSelectionChange", nil, handler: HandlerSpec(property: "onSelectionChange", placeholder: ""))],
      arity: .leaf
    ),
    "CalendarView": TypeSpec(
      name: "CalendarView",
      args: [ArgSpec("selection", "setSelection", animatable: true), ArgSpec("in", nil), ArgSpec("today", nil),
             ArgSpec("onSelectionChange", nil, handler: HandlerSpec(property: "onSelectionChange", placeholder: ""))],
      arity: .leaf
    ),
    "TimePanel": TypeSpec(
      name: "TimePanel",
      args: [ArgSpec("selection", "setSelection", animatable: true),
             ArgSpec("onSelectionChange", nil, handler: HandlerSpec(property: "onSelectionChange", placeholder: ""))],
      arity: .leaf
    ),
    "MenuItem": TypeSpec(
      name: "MenuItem",
      args: [ArgSpec(nil, "setTitle", animatable: true), ArgSpec("checked", "setChecked", animatable: true),
             ArgSpec("shortcut", nil), ArgSpec("role", nil), ArgSpec("disabled", nil),
             ArgSpec("action", nil, handler: HandlerSpec(property: "action", placeholder: ""))],
      arity: .leaf
    ),
    "MenuSeparator": TypeSpec(name: "MenuSeparator", args: [], arity: .leaf),
    "MenuSectionHeader": TypeSpec(name: "MenuSectionHeader", args: [ArgSpec(nil, nil)], arity: .leaf),
    "MenuSearch": TypeSpec(name: "MenuSearch", args: [ArgSpec(nil, nil)], arity: .leaf),
    // The items closure is made afresh each time the panel opens, so it stays opaque in the constructor.
    "Submenu": TypeSpec(name: "Submenu", args: [ArgSpec(nil, nil)], arity: .leaf, takesContent: false),
    // `Menu("Sort") { … }`: the title is reactive; the items closure, made afresh each time the menu
    // opens, is a handler (`presentationContent` gives it the builder), armed on mount, so it may
    // read and write the component's state and build its components.
    "Menu": TypeSpec(
      name: "Menu",
      args: [ArgSpec(nil, "setTitle", animatable: true),
             ArgSpec("items", nil, handler: HandlerSpec(property: "items", placeholder: "", adapter: "presentationContent"))],
      arity: .leaf, takesContent: false
    ),
    // `trailing` is an element expression, kept in the constructor.
    "PaneHeader": TypeSpec(
      name: "PaneHeader",
      args: [ArgSpec(nil, "setTitle"), ArgSpec("detail", "setDetail"), ArgSpec("trailing", nil)],
      arity: .leaf
    ),
    // `badge:` and `badgeColor:` are constant: `setBadge` takes the two together.
    "EditableListRow": TypeSpec(
      name: "EditableListRow",
      args: [ArgSpec(nil, "setLabel"), ArgSpec("badge", nil), ArgSpec("badgeColor", nil),
             ArgSpec("detail", "setDetail"), ArgSpec("selected", "setSelected"), ArgSpec("height", nil),
             ArgSpec("arrowColumn", nil), ArgSpec("expanded", "setExpanded")],
      arity: .leaf
    ),
    // `visibility:` is constant: a row made without an eye has no place for one.
    "TreeRow": TypeSpec(
      name: "TreeRow",
      args: [ArgSpec(nil, "setLabel"), ArgSpec("detail", "setDetail"), ArgSpec("depth", nil),
             ArgSpec("expanded", "setExpanded"), ArgSpec("selected", "setSelected"), ArgSpec("visibility", nil),
             ArgSpec("height", nil), ArgSpec("accessibilityLabel", nil)],
      arity: .leaf
    ),
    "SidebarLink": TypeSpec(
      name: "SidebarLink",
      args: [ArgSpec(nil, "setTitle", animatable: true), ArgSpec("icon", nil), ArgSpec("selected", "setSelected", animatable: true),
             ArgSpec("action", nil, handler: HandlerSpec(property: "action", placeholder: ""))],
      arity: .leaf
    ),
    "TrafficLights": TypeSpec(
      name: "TrafficLights",
      args: [ArgSpec("inactive", "setInactive", animatable: true),
             ArgSpec("onClose", nil, handler: HandlerSpec(property: "onClose", placeholder: "")),
             ArgSpec("onMinimize", nil, handler: HandlerSpec(property: "onMinimize", placeholder: "")),
             ArgSpec("onZoom", nil, handler: HandlerSpec(property: "onZoom", placeholder: ""))],
      arity: .leaf
    ),
    "WindowToolbar": TypeSpec(name: "WindowToolbar", args: [], arity: .single),
    "TitleBar": TypeSpec(name: "TitleBar", args: [ArgSpec(nil, "setTitle", animatable: true), ArgSpec("inactive", nil)], arity: .leaf),
    "DropMarkers": TypeSpec(name: "DropMarkers", args: [ArgSpec("zones", nil), ArgSpec("hovered", "setHovered", animatable: true)], arity: .leaf),
    "DropPreview": TypeSpec(name: "DropPreview", args: [], arity: .leaf),
    "DockTab": TypeSpec(
      name: "DockTab",
      args: [ArgSpec(nil, "setTitle", animatable: true), ArgSpec("selected", "setSelected", animatable: true),
             ArgSpec("style", nil), ArgSpec("icon", nil), ArgSpec("iconColor", nil),
             ArgSpec("isEdited", "setEdited", animatable: true), ArgSpec("badge", "setBadge", animatable: true),
             ArgSpec("onSelect", nil, handler: HandlerSpec(property: "onSelect", placeholder: "")),
             ArgSpec("onClose", nil, handler: HandlerSpec(property: "onClose", placeholder: ""))],
      arity: .leaf
    ),
    "InsertionLine": TypeSpec(name: "InsertionLine", args: [ArgSpec("indent", "setIndent", animatable: true)], arity: .leaf),
    "ScrollIndicator": TypeSpec(
      name: "ScrollIndicator", args: [ArgSpec("length", "setLength", animatable: true), ArgSpec("vertical", nil)], arity: .leaf
    ),
    "Scrim": TypeSpec(name: "Scrim", args: [], arity: .leaf),
    "SidebarTitle": TypeSpec(name: "SidebarTitle", args: [ArgSpec(nil, "setTitle", animatable: true)], arity: .leaf),
    "DockGap": TypeSpec(name: "DockGap", args: [ArgSpec("vertical", nil)], arity: .leaf),
    // An AppKit view in the tree: its host is a value the body passes (a store's, a state's).
    "NativeView": TypeSpec(
      name: "NativeView",
      args: [ArgSpec(nil, "setHost")],
      arity: .leaf
    ),
    "KindBadge": TypeSpec(
      name: "KindBadge",
      args: [ArgSpec(nil, "setLetter", animatable: true), ArgSpec("color", "setColor", animatable: true)],
      arity: .leaf
    ),
    // The path is a binding, adapted from the stack's type-erased values to the state's own
    // array or `NavigationPath`. Its field stays non-generic: a path is not a list's rows, and
    // its `append`/`remove` go through `setPath`, which diffs by prefix. The trailing closure is
    // the root content, attached through `replaceChildren`.
    "NavigationStack": TypeSpec(
      name: "NavigationStack",
      args: [ArgSpec("path", "setPath", animatable: true,
                     binding: HandlerSpec(property: "onPathChange", placeholder: "", adapter: "NavigationStack.adapt"))],
      arity: .multi
    ),
    // A button that navigates. As with `Button`, the trailing closure is the callback — here the
    // destination view — unless it was passed by label or the link has a `value:`, and then it
    // is the label: `NavigationLink("Go") { Detail() }`, `NavigationLink(value: r) { Text("Go") }`.
    // The destination is armed like a handler, so it may build a component.
    "NavigationLink": TypeSpec(
      name: "NavigationLink",
      args: [ArgSpec(nil, "setTitle", animatable: true), ArgSpec("value", "setValue"),
             ArgSpec("destination", nil, handler: HandlerSpec(property: "destination", placeholder: ""))],
      arity: .multi, namedContents: ["label": "replaceChildren"], trailingContentWith: ["value"]
    ),
    // `NavigationSplitView(selection: $selected) { sidebar } detail: { placeholder }`. The
    // selection is adapted from the split view's type-erased value, as a picker's is.
    "NavigationSplitView": TypeSpec(
      name: "NavigationSplitView",
      args: [ArgSpec("selection", "setSelection",
                     binding: HandlerSpec(property: "onSelectionChange", placeholder: "", adapter: "NavigationSplitView.adapt"))],
      arity: .multi, namedContents: ["sidebar": "replaceChildren", "detail": "replaceDetail"]
    ),
    // A numeric binding is adapted: the control works in `Double`, the state in its own type.
    "Slider": TypeSpec(
      name: "Slider",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("value", "setValue", animatable: true,
                     binding: HandlerSpec(property: "onValueChange", placeholder: "", adapter: "Slider.adapt")),
             ArgSpec("in", nil), ArgSpec("step", nil), ArgSpec("tint", "setTint")],
      arity: .leaf
    ),
    "Stepper": TypeSpec(
      name: "Stepper",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("value", "setValue",
                     binding: HandlerSpec(property: "onValueChange", placeholder: "", adapter: "Stepper.adapt")),
             ArgSpec("in", nil), ArgSpec("step", nil)],
      arity: .leaf
    ),
    "TextField": TypeSpec(
      name: "TextField",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("text", "setText", animatable: true, binding: HandlerSpec(property: "onTextChange", placeholder: "")),
             ArgSpec("prompt", "setPrompt", animatable: true)],
      arity: .leaf
    ),
    // Edits a string through a binding, or a document in place.
    "TextEditor": TypeSpec(
      name: "TextEditor",
      args: [ArgSpec("text", "setText", animatable: true, binding: HandlerSpec(property: "onTextChange", placeholder: "")),
             ArgSpec("document", "setDocument", animatable: true)],
      arity: .leaf
    ),
    "SecureField": TypeSpec(
      name: "SecureField",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("text", "setText", animatable: true, binding: HandlerSpec(property: "onTextChange", placeholder: "")),
             ArgSpec("prompt", "setPrompt", animatable: true)],
      arity: .leaf
    ),
    // Its content is the options, each tagged with the value it selects.
    "Picker": TypeSpec(
      name: "Picker",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("selection", "setSelection", animatable: true,
                     binding: HandlerSpec(property: "onSelectionChange", placeholder: "", adapter: "Picker.adapt"))],
      arity: .multi
    ),
    "DisclosureGroup": TypeSpec(
      name: "DisclosureGroup",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("isExpanded", "setIsExpanded", animatable: true,
                     binding: HandlerSpec(property: "onIsExpandedChange", placeholder: ""))],
      arity: .multi
    ),
    // `in:` and `displayedComponents:` are built once.
    "DatePicker": TypeSpec(
      name: "DatePicker",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("selection", "setSelection", binding: HandlerSpec(property: "onSelectionChange", placeholder: "")),
             ArgSpec("in", nil), ArgSpec("displayedComponents", nil)],
      arity: .leaf
    ),
    "ColorPicker": TypeSpec(
      name: "ColorPicker",
      args: [ArgSpec(nil, "setLabel", animatable: true),
             ArgSpec("selection", "setSelection", animatable: true,
                     binding: HandlerSpec(property: "onSelectionChange", placeholder: "")),
             ArgSpec("supportsOpacity", nil)],
      arity: .leaf
    ),
    "ProgressView": TypeSpec(
      name: "ProgressView",
      args: [ArgSpec("value", "setValue", animatable: true), ArgSpec("total", "setTotal", animatable: true)],
      arity: .leaf
    ),
    // The chart presets (`docs/Charts.md`). `Chart` itself takes marks, not elements, so it is
    // built in code, outside a body.
    "Gauge": TypeSpec(
      name: "Gauge",
      args: [ArgSpec("value", "setValue"), ArgSpec("in", nil), ArgSpec("style", nil), ArgSpec("thresholds", nil),
             ArgSpec("label", nil), ArgSpec("suffix", nil)],
      arity: .leaf
    ),
    "Sparkline": TypeSpec(
      name: "Sparkline", args: [ArgSpec(nil, nil), ArgSpec("color", nil), ArgSpec("area", nil), ArgSpec("size", nil)], arity: .leaf
    ),
    "StatTile": TypeSpec(
      name: "StatTile",
      args: [ArgSpec(nil, nil), ArgSpec("value", nil), ArgSpec("delta", nil), ArgSpec("spark", nil), ArgSpec("color", nil), ArgSpec("width", nil)],
      arity: .leaf
    ),
    // The profiler's widgets (`MetalGraphicsCore/Profiling`). The data and the view's state are
    // reactive; the callbacks are modifiers of the element, set in code.
    "FrameStrip": TypeSpec(
      name: "FrameStrip",
      args: [ArgSpec("phases", "setPhases"), ArgSpec("phaseCount", nil), ArgSpec("kinds", "setKinds"), ArgSpec("hues", nil),
             ArgSpec("first", "setFirst"), ArgSpec("selected", "setSelected"), ArgSpec("range", "setRange"),
             ArgSpec("maxMilliseconds", "setMaxMilliseconds"), ArgSpec("label", nil)],
      arity: .leaf
    ),
    "TimelineTrack": TypeSpec(
      name: "TimelineTrack",
      args: [ArgSpec("zones", "setZones"), ArgSpec("visibleStart", "setVisibleStart"), ArgSpec("visibleEnd", "setVisibleEnd"),
             ArgSpec("selected", "setSelected"), ArgSpec("label", nil)],
      arity: .leaf
    ),
    "FlameGraph": TypeSpec(
      name: "FlameGraph",
      args: [ArgSpec("nodes", "setNodes"), ArgSpec("selected", "setSelected"), ArgSpec("label", nil)],
      arity: .leaf
    ),
  ]

  /// What the text modifiers act on in place.
  static let textStyled: Set<String> = ["Text", "TextStyleElement"]

  /// The text modifiers that style a run: what an operand of `Text + Text` may have. The others
  /// style a paragraph, and SwiftUI rejects them on an operand too.
  static let runModifiers: Set<String> = [
    "font", "foregroundColor", "foregroundStyle", "fontWeight", "fontDesign", "bold", "italic", "monospaced",
    "monospacedDigit", "underline", "strikethrough", "kerning", "tracking", "baselineOffset",
  ]
  static let paragraphModifiers: Set<String> = [
    "lineLimit", "multilineTextAlignment", "truncationMode", "lineSpacing", "minimumScaleFactor", "textCase",
  ]
  static var textModifiers: Set<String> { runModifiers.union(paragraphModifiers) }

  /// Elements that hold no text the macro cannot see: every `Text` under them is written in the
  /// body. A text style set around a subtree of only these, and `Text`s, is folded into those
  /// texts at compile time. A control with a string label, a list's rows or a table's cells
  /// hide theirs, so a style around them stays a `TextStyleElement`.
  static let textFreeTypes: Set<String> = [
    "Rectangle", "Background", "Frame", "Padding", "VStack", "HStack", "ZStack", "Grid", "GridRow",
    "WrapStack", "ViewThatFits", "LayoutView", "ExpandedFrame", "ScrollView", "Image", "VectorCanvas", "Circle", "Ellipse",
    "RoundedRectangle", "Capsule", "Path", "Divider", "Spacer", "FlexFrame", "EmptyElement", "Form",
    "AnimatedIcon",
  ]

  /// Every one animates: colour and size interpolate, and what the others' relayout moves
  /// slides.
  static func textModifier(
    _ name: String, labels: [String?] = [nil], setter: String?, animatable: Bool = true,
    argSetters: [ArgSpec]? = nil, inPlaceOn: Set<String> = textStyled
  ) -> ModifierSpec {
    ModifierSpec(
      name: name, labels: labels, produces: "TextStyleElement", setter: setter, combine: .identity,
      animatable: animatable, inPlaceOn: inPlaceOn, wrapsOtherwise: true, argSetters: argSetters
    )
  }

  /// What the macro sets a folded chain of constant text modifiers with, in place.
  static let applyStyle = ModifierSpec(
    name: "applyStyle", labels: [nil], produces: "TextStyleElement", setter: nil, combine: .identity,
    inPlaceOn: textStyled
  )

  /// What `.disabled` can be called on.
  static let formControls: Set<String> = [
    "Toggle", "Button", "Slider", "Stepper", "TextField", "SecureField", "Picker", "DisclosureGroup",
    "DatePicker", "ColorPicker", "ColorWell", "NavigationLink",
  ]

  static let flexFrameArgs: [ArgSpec] = [
    ArgSpec("minWidth", "setMinWidth", animatable: true), ArgSpec("idealWidth", "setIdealWidth", animatable: true),
    ArgSpec("maxWidth", "setMaxWidth", animatable: true), ArgSpec("minHeight", "setMinHeight", animatable: true),
    ArgSpec("idealHeight", "setIdealHeight", animatable: true), ArgSpec("maxHeight", "setMaxHeight", animatable: true),
    ArgSpec("alignment", "setAlignment", animatable: true),
  ]

  /// Modifiers spelled the same that make different elements, or bind differently, told apart by
  /// their argument labels. The first overload that accepts a call's labels is the one.
  static let modifierOverloads: [String: [ModifierSpec]] = [
    "padding": [
      // `.padding(.horizontal, 8)`: both into one inset.
      ModifierSpec(
        name: "padding", labels: [nil, nil],
        produces: "Padding", setter: "setInset", combine: .construct("Inset"), animatable: true, exactLabels: true
      ),
      // `.padding(Inset(…))`, `.padding(8)`, `.padding(.horizontal)` or `.padding()`: the setter
      // is overloaded on the argument's type.
      ModifierSpec(
        name: "padding", labels: [nil],
        produces: "Padding", setter: "setInset", combine: .identity, animatable: true
      ),
    ],
    "offset": [
      ModifierSpec(
        name: "offset", labels: [nil],
        produces: "EffectElement", setter: "setOffset", combine: .identity, animatable: true,
        inPlaceOn: vectorShapes, wrapsOtherwise: true, exactLabels: true
      ),
      ModifierSpec(
        name: "offset", labels: ["x", "y"],
        produces: "EffectElement", setter: "setOffset", combine: .float2, animatable: true,
        inPlaceOn: vectorShapes, wrapsOtherwise: true, exactLabels: true
      ),
      // One of the two: built once, like the element.
      ModifierSpec(
        name: "offset", labels: ["x", "y"],
        produces: "EffectElement", setter: nil, combine: .identity,
        inPlaceOn: vectorShapes, wrapsOtherwise: true
      ),
    ],
    "position": [
      ModifierSpec(
        name: "position", labels: [nil],
        produces: "PositionElement", setter: "setPoint", combine: .identity, animatable: true, exactLabels: true
      ),
      ModifierSpec(
        name: "position", labels: ["x", "y"],
        produces: "PositionElement", setter: "setPoint", combine: .float2, animatable: true, exactLabels: true
      ),
      ModifierSpec(name: "position", labels: ["x", "y"], produces: "PositionElement", setter: nil, combine: .identity),
    ],
    "background": [
      ModifierSpec(
        name: "background", labels: [nil],
        produces: "Background", setter: "setColor", combine: .identity, animatable: true, exactLabels: true
      ),
      // `.background(.blue, in: .capsule)`: the color and the shape each on their own.
      ModifierSpec(
        name: "background", labels: [nil, "in"],
        produces: "Background", setter: nil, combine: .identity,
        argSetters: [ArgSpec(nil, "setColor", animatable: true), ArgSpec("in", "setShape", animatable: true)],
        exactLabels: true
      ),
      contentModifier("background"),
    ],
    "frame": [
      // Both sides: one animatable size, as it always was.
      ModifierSpec(
        name: "frame", labels: ["width", "height"],
        produces: "Frame", setter: "setSize", combine: .float2, animatable: true, exactLabels: true
      ),
      // Either side, or none, and an alignment: each bound on its own.
      ModifierSpec(
        name: "frame", labels: ["width", "height", "alignment"],
        produces: "Frame", setter: nil, combine: .identity,
        argSetters: [ArgSpec("width", "setWidth", animatable: true), ArgSpec("height", "setHeight", animatable: true),
                     ArgSpec("alignment", "setAlignment", animatable: true)]
      ),
      ModifierSpec(
        name: "frame", labels: flexFrameArgs.map(\.label),
        produces: "FlexFrame", setter: nil, combine: .identity, argSetters: flexFrameArgs
      ),
    ],
    "sheet": [presentation("sheet"), itemPresentation("sheet")],
    "fullScreenCover": [presentation("fullScreenCover"), itemPresentation("fullScreenCover")],
  ]

  // MARK: - Presentations

  /// `isPresented: $shown`, lowered: the value bound to `setIsPresented`, and the write-back
  /// armed into `onIsPresentedChange`.
  static let isPresentedArg = ArgSpec(
    "isPresented", "setIsPresented", binding: HandlerSpec(property: "onIsPresentedChange", placeholder: "")
  )

  /// `.sheet(isPresented:onDismiss:content:)` and its kind. The content builds what shows each
  /// time it is presented, so it is a handler: armed on mount, and free to build a component.
  /// `onDismiss:` is a handler too. `.popover` takes its constant anchor and edge instead of
  /// `onDismiss:`; `.alert` and `.confirmationDialog` a reactive title first, their buttons as
  /// `actions:` and a `message:`.
  static func presentation(
    _ name: String, main: String = "content", title: Bool = false, constants: [String] = [],
    onDismiss: Bool = true
  ) -> ModifierSpec {
    var labels: [String?] = title ? [nil] : []
    labels += ["isPresented"] + constants + (onDismiss ? ["onDismiss"] : []) + [main] + (title ? ["message"] : [])
    var setters = title ? [ArgSpec(nil, "setTitle")] : []
    setters += [isPresentedArg] + constants.map { ArgSpec($0, nil) }
    var others: [HandlerSpec] = []
    if onDismiss {
      others.append(HandlerSpec(property: "onDismiss", placeholder: "", label: "onDismiss"))
    }
    if title {
      others.append(HandlerSpec(property: "message", placeholder: "", adapter: "presentationContent", label: "message"))
    }
    return ModifierSpec(
      name: name, labels: labels, produces: "PresentationElement", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "content", placeholder: "", adapter: "presentationContent", label: main),
      argSetters: setters, labeledHandlers: others
    )
  }

  /// `.sheet(item:onDismiss:content:)`: `item: $selected` is lowered like `isPresented:`, and the
  /// state's type types the element, `ItemPresentationElement<Route>`.
  static func itemPresentation(_ name: String) -> ModifierSpec {
    ModifierSpec(
      name: name, labels: ["item", "onDismiss", "content"], produces: "ItemPresentationElement",
      setter: nil, combine: .identity,
      handler: HandlerSpec(property: "itemContent", placeholder: "", adapter: "presentationItemContent", label: "content"),
      argSetters: [ArgSpec("item", "setItem", binding: HandlerSpec(property: "onItemChange", placeholder: ""))],
      labeledHandlers: [HandlerSpec(property: "onDismiss", placeholder: "", label: "onDismiss")],
      genericOverBindingOf: "item"
    )
  }

  /// `.overlay(alignment:) { … }` and `.background(alignment:) { … }`.
  static func contentModifier(_ name: String) -> ModifierSpec {
    ModifierSpec(
      name: name, labels: ["alignment", "content"],
      produces: "OverlayElement", setter: nil, combine: .identity,
      argSetters: [ArgSpec("alignment", "setAlignment", animatable: true)], takesContent: true
    )
  }

  /// The modifier `name` called with `labels`, or nil when there is none.
  static func modifier(named name: String, labels: [String?]) -> ModifierSpec? {
    if let overloads = modifierOverloads[name] {
      return overloads.first { $0.accepts(labels) }
    }
    return modifiers[name]
  }

  static let modifiers: [String: ModifierSpec] = [
    // In place on any element: a priority is read through the wrappers around it.
    "layoutPriority": ModifierSpec(
      name: "layoutPriority", labels: [nil],
      produces: "UIElement", setter: "setLayoutPriority", combine: .identity, animatable: true, inPlaceOnAny: true
    ),
    "overlay": contentModifier("overlay"),
    // Constant, as in SwiftUI.
    "fixedSize": ModifierSpec(
      name: "fixedSize", labels: ["horizontal", "vertical"], produces: "FixedSizeElement", setter: nil, combine: .identity
    ),
    // How a `Grid` lays out a cell: in place on any element, read through its wrappers.
    "gridCellColumns": ModifierSpec(
      name: "gridCellColumns", labels: [nil], produces: "UIElement", setter: "setGridCellColumns",
      combine: .identity, animatable: true, inPlaceOnAny: true
    ),
    "gridColumnAlignment": ModifierSpec(
      name: "gridColumnAlignment", labels: [nil], produces: "UIElement", setter: "setGridColumnAlignment",
      combine: .identity, animatable: true, inPlaceOnAny: true
    ),
    "gridCellAnchor": ModifierSpec(
      name: "gridCellAnchor", labels: [nil], produces: "UIElement", setter: "setGridCellAnchor",
      combine: .identity, animatable: true, inPlaceOnAny: true
    ),
    "gridCellUnsizedAxes": ModifierSpec(
      name: "gridCellUnsizedAxes", labels: [nil], produces: "UIElement", setter: "setGridCellUnsizedAxes",
      combine: .identity, animatable: true, inPlaceOnAny: true
    ),
    "clipped": ModifierSpec(name: "clipped", labels: [], produces: "ClipElement", setter: nil, combine: .identity),
    // Corner radii animate; a change of shape kind snaps.
    "clipShape": ModifierSpec(
      name: "clipShape", labels: [nil],
      produces: "ClipElement", setter: "setShape", combine: .identity, animatable: true
    ),
    "cornerRadius": ModifierSpec(
      name: "cornerRadius", labels: [nil],
      produces: "ClipElement", setter: "setCornerRadius", combine: .identity, animatable: true
    ),
    "border": ModifierSpec(
      name: "border", labels: [nil, "width", "in"],
      produces: "BorderElement", setter: nil, combine: .identity,
      argSetters: [ArgSpec(nil, "setColor", animatable: true), ArgSpec("width", "setLineWidth", animatable: true),
                   ArgSpec("in", "setShape", animatable: true)]
    ),
    "shadow": ModifierSpec(
      name: "shadow", labels: ["color", "radius", "x", "y"],
      produces: "ShadowElement", setter: nil, combine: .identity,
      argSetters: [ArgSpec("color", "setColor", animatable: true), ArgSpec("radius", "setRadius", animatable: true),
                   ArgSpec("x", "setX", animatable: true), ArgSpec("y", "setY", animatable: true)]
    ),
    "blur": ModifierSpec(
      name: "blur", labels: ["radius"],
      produces: "BlurElement", setter: nil, combine: .identity,
      argSetters: [ArgSpec("radius", "setRadius", animatable: true)]
    ),
    // `.glass(.thin, in: .rect(cornerRadius: 16))`: the material snaps, the shape animates.
    "glass": ModifierSpec(
      name: "glass", labels: [nil, "in"],
      produces: "GlassBackground", setter: nil, combine: .identity,
      argSetters: [ArgSpec(nil, "setMaterial"), ArgSpec("in", "setShape", animatable: true)]
    ),
    // `.contextMenu { … }`: a right click opens the items, a handler like `Menu`'s, armed on mount.
    "contextMenu": ModifierSpec(
      name: "contextMenu", labels: [nil],
      produces: "ContextMenuElement", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "items", placeholder: "()", adapter: "presentationContent")
    ),
    // A tooltip after the pointer rests on the element.
    "help": ModifierSpec(
      name: "help", labels: [nil],
      produces: "HelpElement", setter: "setText", combine: .identity, animatable: true
    ),
    // A subtree drawn light or dark, or with a theme of its own, whatever the window's is.
    "colorScheme": ModifierSpec(
      name: "colorScheme", labels: [nil],
      produces: "ThemeScopeElement", setter: "setAppearance", combine: .identity, animatable: true
    ),
    "theme": ModifierSpec(
      name: "theme", labels: [nil],
      produces: "ThemeScopeElement", setter: "setTheme", combine: .identity, animatable: true
    ),
    // The closure is copied as written and runs at layout time; nothing in it is bound.
    "alignmentGuide": ModifierSpec(
      name: "alignmentGuide", labels: [nil, "computeValue"],
      produces: "UIElement", setter: nil, combine: .identity, inPlaceOnAny: true
    ),
    "hidden": ModifierSpec(
      name: "hidden", labels: [], produces: "UIElement", setter: nil, combine: .identity, inPlaceOnAny: true
    ),
    // Reorders what is drawn; nothing to interpolate.
    "zIndex": ModifierSpec(
      name: "zIndex", labels: [nil],
      produces: "UIElement", setter: "setZIndex", combine: .identity, inPlaceOnAny: true
    ),
    "opacity": ModifierSpec(
      name: "opacity", labels: [nil],
      produces: "EffectElement", setter: "setOpacity", combine: .identity, animatable: true,
      inPlaceOn: vectorShapes, wrapsOtherwise: true
    ),
    // How a vector shape is painted and moved.
    "fill": ModifierSpec(
      name: "fill", labels: [nil],
      produces: "Path", setter: "setColor", combine: .identity, animatable: true, inPlaceOn: vectorShapes
    ),
    "stroke": ModifierSpec(
      name: "stroke", labels: [nil, "lineWidth"],
      produces: "Path", setter: nil, combine: .identity, inPlaceOn: vectorShapes,
      argSetters: [ArgSpec(nil, "setColor", animatable: true), ArgSpec("lineWidth", "setLineWidth", animatable: true)]
    ),
    "trim": ModifierSpec(
      name: "trim", labels: ["from", "to"],
      produces: "Path", setter: nil, combine: .identity, inPlaceOn: vectorShapes,
      argSetters: [ArgSpec("from", "setTrimFrom", animatable: true), ArgSpec("to", "setTrimTo", animatable: true)]
    ),
    "rotationEffect": ModifierSpec(
      name: "rotationEffect", labels: [nil, "anchor"],
      produces: "Path", setter: nil, combine: .identity, inPlaceOn: vectorShapes,
      argSetters: [ArgSpec(nil, "setRotation", animatable: true), ArgSpec("anchor", "setRotationAnchor")]
    ),
    "scaleEffect": ModifierSpec(
      name: "scaleEffect", labels: [nil, "anchor"],
      produces: "Path", setter: nil, combine: .identity, inPlaceOn: vectorShapes,
      argSetters: [ArgSpec(nil, "setScale", animatable: true), ArgSpec("anchor", "setScaleAnchor")]
    ),
    // Only `trigger` is reactive: the tracks are built once, with the element.
    "keyframes": ModifierSpec(
      name: "keyframes", labels: [nil, "trigger"],
      produces: "KeyframeElement", setter: "setTrigger", combine: .labeled("trigger")
    ),
    "scrollDisabled": ModifierSpec(
      name: "scrollDisabled", labels: [nil],
      produces: "ScrollView", setter: "setScrollDisabled", combine: .identity, inPlaceOn: ["ScrollView"]
    ),
    "scrollIndicators": ModifierSpec(
      name: "scrollIndicators", labels: [nil],
      produces: "ScrollView", setter: "setIndicatorVisibility", combine: .identity, inPlaceOn: ["ScrollView"]
    ),
    // Constant: an id is what `ScrollViewProxy.scrollTo` finds the element by.
    "id": ModifierSpec(
      name: "id", labels: [nil],
      produces: "IDElement", setter: nil, combine: .identity
    ),
    // Text styling. On a `Text` each sets its own style; on a `TextStyleElement` it adds to that
    // element's; on anything else it wraps it in a `TextStyleElement`, whose style every text
    // inside inherits. `produces` is only that last case's: an in-place link is typed as its
    // receiver.
    "font": textModifier("font", setter: "setFont"),
    "foregroundColor": textModifier(
      "foregroundColor", setter: "setForegroundColor", inPlaceOn: textStyled.union(["Image", "AnimatedIcon"])
    ),
    "foregroundStyle": textModifier(
      "foregroundStyle", setter: "setForegroundColor", inPlaceOn: textStyled.union(["Image"])
    ),
    "fontWeight": textModifier("fontWeight", setter: "setFontWeight"),
    "fontDesign": textModifier("fontDesign", setter: "setFontDesign"),
    "bold": textModifier("bold", setter: "setBold"),
    "italic": textModifier("italic", setter: "setItalic"),
    "monospaced": textModifier("monospaced", setter: "setMonospaced"),
    "monospacedDigit": textModifier("monospacedDigit", labels: [], setter: nil),
    "underline": textModifier(
      "underline", labels: [nil, "color"], setter: nil,
      argSetters: [ArgSpec(nil, "setUnderline", animatable: true), ArgSpec("color", "setUnderlineColor", animatable: true)]
    ),
    "strikethrough": textModifier(
      "strikethrough", labels: [nil, "color"], setter: nil,
      argSetters: [ArgSpec(nil, "setStrikethrough", animatable: true), ArgSpec("color", "setStrikethroughColor", animatable: true)]
    ),
    "kerning": textModifier("kerning", setter: "setKerning"),
    "tracking": textModifier("tracking", setter: "setTracking"),
    "baselineOffset": textModifier("baselineOffset", setter: "setBaselineOffset"),
    "lineLimit": textModifier("lineLimit", setter: "setLineLimit"),
    "multilineTextAlignment": textModifier("multilineTextAlignment", setter: "setMultilineTextAlignment"),
    "truncationMode": textModifier("truncationMode", setter: "setTruncationMode"),
    "lineSpacing": textModifier("lineSpacing", setter: "setLineSpacing"),
    "minimumScaleFactor": textModifier("minimumScaleFactor", setter: "setMinimumScaleFactor"),
    "textCase": textModifier("textCase", setter: "setTextCase"),
    // A text field's icon: constant, built once with it.
    "leadingIcon": ModifierSpec(
      name: "leadingIcon", labels: [nil], produces: "TextField", setter: nil, combine: .identity,
      inPlaceOn: ["TextField", "SecureField"]
    ),
    // An animated glyph's size and pace: set on it in place.
    "iconSize": ModifierSpec(
      name: "iconSize", labels: [nil], produces: "AnimatedIcon", setter: "setIconSize", combine: .identity,
      animatable: true, inPlaceOn: ["AnimatedIcon"]
    ),
    "scale": ModifierSpec(
      name: "scale", labels: [nil], produces: "AnimatedIcon", setter: "setScale", combine: .identity,
      animatable: true, inPlaceOn: ["AnimatedIcon"]
    ),
    "speed": ModifierSpec(
      name: "speed", labels: [nil], produces: "AnimatedIcon", setter: "setSpeed", combine: .identity,
      animatable: true, inPlaceOn: ["AnimatedIcon"]
    ),
    // How an image is sized and drawn: constant, built once with it.
    "resizable": ModifierSpec(
      name: "resizable", labels: [], produces: "Image", setter: nil, combine: .identity,
      inPlaceOn: ["Image", "VectorCanvas"]
    ),
    // On an image, its own; on anything else, an `AspectRatioElement` around it.
    "aspectRatio": ModifierSpec(
      name: "aspectRatio", labels: [nil, "contentMode"],
      produces: "AspectRatioElement", setter: nil, combine: .identity, inPlaceOn: ["Image"], wrapsOtherwise: true
    ),
    "scaledToFit": ModifierSpec(
      name: "scaledToFit", labels: [], produces: "AspectRatioElement", setter: nil, combine: .identity,
      inPlaceOn: ["Image"], wrapsOtherwise: true
    ),
    "scaledToFill": ModifierSpec(
      name: "scaledToFill", labels: [], produces: "AspectRatioElement", setter: nil, combine: .identity,
      inPlaceOn: ["Image"], wrapsOtherwise: true
    ),
    "renderingMode": ModifierSpec(
      name: "renderingMode", labels: [nil],
      produces: "Image", setter: nil, combine: .identity, inPlaceOn: ["Image"]
    ),
    "interpolation": ModifierSpec(
      name: "interpolation", labels: [nil],
      produces: "Image", setter: nil, combine: .identity, inPlaceOn: ["Image"]
    ),
    // Constant: a transition is how an element enters and leaves, not a value that changes.
    "transition": ModifierSpec(
      name: "transition", labels: [nil],
      produces: "TransitionElement", setter: nil, combine: .identity
    ),
    "animation": ModifierSpec(
      name: "animation", labels: [nil, "value"],
      produces: "", setter: nil, combine: .identity, isScope: true
    ),
    // The handler is opaque: closure bodies are never dependency sites.
    // On a vector shape, hit only inside its outline.
    "onTap": ModifierSpec(
      name: "onTap", labels: [nil],
      produces: "HittableView", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onTap", placeholder: "{ _ in }"),
      inPlaceOn: vectorShapes, wrapsOtherwise: true
    ),
    "onHover": ModifierSpec(
      name: "onHover", labels: [nil],
      produces: "HittableView", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onHover", placeholder: "{ _, _ in }"),
      inPlaceOn: vectorShapes, wrapsOtherwise: true
    ),
    // The action is a handler, armed on mount; `for:` and `of:` are built once.
    "onGeometryChange": ModifierSpec(
      name: "onGeometryChange", labels: ["for", "of", "action"],
      produces: "GeometryChangeElement", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "action", placeholder: "{ _ in }"), genericOverTypeOf: "for"
    ),
    // The payload is reactive, so a row's draggable carries its current value; the preview is
    // content, applied through `DraggableElement.replaceContent`.
    "draggable": ModifierSpec(
      name: "draggable", labels: [nil, "preview"],
      produces: "DraggableElement", setter: nil, combine: .identity,
      argSetters: [ArgSpec(nil, "setDragPayload")], takesContent: true, contentLabel: "preview"
    ),
    // Two handlers: the drop, and whether a drag is over it. `for:` is built once.
    "dropDestination": ModifierSpec(
      name: "dropDestination", labels: ["for", "action", "isTargeted"],
      produces: "DropDestinationElement", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "action", placeholder: "{ _, _ in false }"),
      genericOverTypeOf: "for",
      labeledHandlers: [HandlerSpec(property: "isTargeted", placeholder: "{ _ in }", label: "isTargeted")]
    ),
    // On a `VList` or `HList`: drag-to-reorder its rows.
    "onMove": ModifierSpec(
      name: "onMove", labels: ["perform"],
      produces: "ReorderElement", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "action", placeholder: "{ _, _ in }", label: "perform")
    ),
    "onPress": ModifierSpec(
      name: "onPress", labels: [nil],
      produces: "HittableView", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onPress", placeholder: "{ _, _ in }"),
      inPlaceOn: vectorShapes, wrapsOtherwise: true
    ),
    // Pointer. At runtime each sets its part of the plain `HittableView` it is called on, when
    // it has one free, and wraps anything else; the link is a `HittableView` either way. The
    // coordinate space and click count are built once; the handler is armed on mount.
    "pointerStyle": ModifierSpec(
      name: "pointerStyle", labels: [nil],
      produces: "HittableView", setter: "setPointerStyle", combine: .identity,
      inPlaceOn: vectorShapes.union(["Button", "NavigationLink"]), wrapsOtherwise: true
    ),
    "onContinuousHover": ModifierSpec(
      name: "onContinuousHover", labels: ["coordinateSpace", "perform"],
      produces: "HittableView", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onContinuousHover", placeholder: "{ _ in }", label: "perform"),
      inPlaceOn: vectorShapes, wrapsOtherwise: true
    ),
    // Built with a placeholder taking the location, whichever overload was written; the adapter
    // fits either closure to `tapAction`.
    "onTapGesture": ModifierSpec(
      name: "onTapGesture", labels: ["count", "coordinateSpace", "perform"],
      produces: "HittableView", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "tapAction", placeholder: "{ _ in }", adapter: "HittableView.tapAction", label: "perform"),
      inPlaceOn: vectorShapes, wrapsOtherwise: true
    ),
    // The gesture is armed whole: its closures capture `self`. Anything else in it is read
    // then, on mount, and does not follow state.
    "gesture": ModifierSpec(
      name: "gesture", labels: [nil],
      produces: "HittableView", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "gesture", placeholder: "(EmptyGesture())", isArgument: true),
      inPlaceOn: vectorShapes, wrapsOtherwise: true
    ),
    "contentShape": ModifierSpec(
      name: "contentShape", labels: [nil],
      produces: "HittableView", setter: "setContentShape", combine: .identity
    ),
    "allowsHitTesting": ModifierSpec(
      name: "allowsHitTesting", labels: [nil],
      produces: "UIElement", setter: "setAllowsHitTesting", combine: .identity, inPlaceOnAny: true
    ),
    // Every overload makes the same element with the same handler, so one spec covers them. The
    // key, keys, characters and phases are built once.
    "onKeyPress": ModifierSpec(
      name: "onKeyPress", labels: [nil, "keys", "characters", "phases", "action"],
      produces: "KeyPressElement", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "action", placeholder: "{ _ in .ignored }", adapter: "KeyPressElement.adapt")
    ),
    // Wraps the subtree in a `TextSelectionScope` (or leaves it, when disabled): constant.
    "textSelection": ModifierSpec(
      name: "textSelection", labels: [nil], produces: "UIElement", setter: nil, combine: .identity
    ),
    "focusable": ModifierSpec(
      name: "focusable", labels: [nil],
      produces: "FocusableElement", setter: "setFocusable", combine: .identity
    ),
    // In place: they set the focusable element's own focus and handler.
    "focused": ModifierSpec(
      name: "focused", labels: [nil],
      produces: "FocusableElement", setter: "setFocused", combine: .identity,
      inPlaceOn: ["FocusableElement", "TextField", "SecureField"]
    ),
    "onFocusChange": ModifierSpec(
      name: "onFocusChange", labels: [nil],
      produces: "FocusableElement", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onFocusChange", placeholder: "{ _ in }"),
      inPlaceOn: ["FocusableElement"]
    ),
    // Forms. A tag is what a picker option selects: constant, like an id.
    "tag": ModifierSpec(
      name: "tag", labels: [nil], produces: "UIElement", setter: nil, combine: .identity, inPlaceOnAny: true
    ),
    "menuIndicator": ModifierSpec(
      name: "menuIndicator", labels: [nil],
      produces: "Picker", setter: "setMenuIndicator", combine: .identity, animatable: true, inPlaceOn: ["Picker"]
    ),
    "pickerStyle": ModifierSpec(
      name: "pickerStyle", labels: [nil],
      produces: "Picker", setter: "setPickerStyle", combine: .identity, animatable: true, inPlaceOn: ["Picker"]
    ),
    "buttonStyle": ModifierSpec(
      name: "buttonStyle", labels: [nil],
      produces: "Button", setter: "setButtonStyle", combine: .identity, animatable: true,
      inPlaceOn: ["Button", "NavigationLink"]
    ),
    // The destination builds the page for a value, so it is a handler: armed on mount, and free
    // to build a component. `for:` types the field, `NavigationDestinationElement<Route>`, which
    // is what gives the armed closure its parameter type. No placeholder: built without a
    // closure, the destination is unarmed, so a value waiting for it is not resolved to a stand-in.
    "navigationDestination": ModifierSpec(
      name: "navigationDestination", labels: ["for", "destination"],
      produces: "NavigationDestinationElement", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "destination", placeholder: "", label: "destination"),
      genericOverTypeOf: "for"
    ),
    "navigationTitle": ModifierSpec(
      name: "navigationTitle", labels: [nil],
      produces: "NavigationTitleElement", setter: "setTitle", combine: .identity
    ),
    "navigationBackground": ModifierSpec(
      name: "navigationBackground", labels: [nil],
      produces: "NavigationBackgroundElement", setter: "setBackground", combine: .identity
    ),
    "popover": presentation("popover", constants: ["attachmentAnchor", "arrowEdge"], onDismiss: false),
    "alert": presentation("alert", main: "actions", title: true, onDismiss: false),
    "confirmationDialog": presentation(
      "confirmationDialog", main: "actions", title: true, constants: ["titleVisibility"], onDismiss: false
    ),
    // Applies to what is presented from then on.
    "presentationWindow": ModifierSpec(
      name: "presentationWindow", labels: [nil],
      produces: "PresentationWindowStyleElement", setter: "setStyle", combine: .identity
    ),
    "datePickerStyle": ModifierSpec(
      name: "datePickerStyle", labels: [nil],
      produces: "DatePicker", setter: "setDatePickerStyle", combine: .identity, animatable: true, inPlaceOn: ["DatePicker"]
    ),
    "disabled": ModifierSpec(
      name: "disabled", labels: [nil],
      produces: "FormControl", setter: "setDisabled", combine: .identity, animatable: true, inPlaceOn: formControls
    ),
    // A name for automation when the control's caption is beside it; nothing is drawn.
    "accessibilityLabel": ModifierSpec(
      name: "accessibilityLabel", labels: [nil],
      produces: "FormControl", setter: "setAccessibilityLabel", combine: .identity, inPlaceOn: formControls
    ),
    "label": ModifierSpec(
      name: "label", labels: [nil],
      produces: "TextEditor", setter: "setLabel", combine: .identity, inPlaceOn: ["TextEditor"]
    ),
    "lineWrapping": ModifierSpec(
      name: "lineWrapping", labels: [nil],
      produces: "TextEditor", setter: "setLineWrapping", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "lineNumbers": ModifierSpec(
      name: "lineNumbers", labels: [nil],
      produces: "TextEditor", setter: "setShowsLineNumbers", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "editorTheme": ModifierSpec(
      name: "editorTheme", labels: [nil],
      produces: "TextEditor", setter: "setTheme", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "editable": ModifierSpec(
      name: "editable", labels: [nil],
      produces: "TextEditor", setter: "setIsEditable", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "styler": ModifierSpec(
      name: "styler", labels: [nil],
      produces: "TextEditor", setter: "setStyler", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "searchQuery": ModifierSpec(
      name: "searchQuery", labels: [nil],
      produces: "TextEditor", setter: "setSearchQuery", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "diagnostics": ModifierSpec(
      name: "diagnostics", labels: [nil],
      produces: "TextEditor", setter: "setDiagnostics", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "attachmentProvider": ModifierSpec(
      name: "attachmentProvider", labels: [nil],
      produces: "TextEditor", setter: "setAttachmentProvider", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "searchOptions": ModifierSpec(
      name: "searchOptions", labels: [nil],
      produces: "TextEditor", setter: "setSearchOptions", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "bracketMatching": ModifierSpec(
      name: "bracketMatching", labels: [nil],
      produces: "TextEditor", setter: "setMatchesBrackets", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "autoClosingPairs": ModifierSpec(
      name: "autoClosingPairs", labels: [nil],
      produces: "TextEditor", setter: "setAutoClosingPairs", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "foldingRanges": ModifierSpec(
      name: "foldingRanges", labels: [nil],
      produces: "TextEditor", setter: "setFoldingRanges", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "controller": ModifierSpec(
      name: "controller", labels: [nil],
      produces: "TextEditor", setter: "setController", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "followsTail": ModifierSpec(
      name: "followsTail", labels: [nil],
      produces: "TextEditor", setter: "setFollowsTail", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "editFilter": ModifierSpec(
      name: "editFilter", labels: [nil],
      produces: "TextEditor", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "editFilter", placeholder: "{ _, _ in true }"),
      inPlaceOn: ["TextEditor"]
    ),
    "caretBlink": ModifierSpec(
      name: "caretBlink", labels: [nil],
      produces: "TextEditor", setter: "setCaretBlinks", combine: .identity, animatable: true, inPlaceOn: ["TextEditor"]
    ),
    "onCommand": ModifierSpec(
      name: "onCommand", labels: [nil],
      produces: "TextEditor", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onCommand", placeholder: "{ _ in false }"),
      inPlaceOn: ["TextEditor"]
    ),
    "onTextHover": ModifierSpec(
      name: "onTextHover", labels: [nil],
      produces: "TextEditor", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onTextHover", placeholder: "{ _, _ in }"),
      inPlaceOn: ["TextEditor"]
    ),
    "onCommandClick": ModifierSpec(
      name: "onCommandClick", labels: [nil],
      produces: "TextEditor", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onCommandClick", placeholder: "{ _ in }"),
      inPlaceOn: ["TextEditor"]
    ),
    "onSearchChange": ModifierSpec(
      name: "onSearchChange", labels: [nil],
      produces: "TextEditor", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onSearchChange", placeholder: "{ _, _ in }"),
      inPlaceOn: ["TextEditor"]
    ),
    "onSelectionChange": ModifierSpec(
      name: "onSelectionChange", labels: [nil],
      produces: "TextEditor", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onSelectionChange", placeholder: "{ _ in }"),
      inPlaceOn: ["TextEditor"]
    ),
    "onEdit": ModifierSpec(
      name: "onEdit", labels: [nil],
      produces: "TextField", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onEdit", placeholder: "{ _ in }"),
      inPlaceOn: ["TextField", "SecureField"]
    ),
    "onSubmit": ModifierSpec(
      name: "onSubmit", labels: [nil],
      produces: "TextField", setter: nil, combine: .identity,
      handler: HandlerSpec(property: "onSubmit", placeholder: "{}"),
      inPlaceOn: ["TextField", "SecureField"]
    ),
  ]
}
