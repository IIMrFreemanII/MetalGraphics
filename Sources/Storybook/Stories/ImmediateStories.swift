import ImmediateBridge
import ImmediateUI
import MetalGraphicsLib
import simd

/// The immediate-mode widgets (`Sources/ImmediateUI`), each family drawn by an `ImmediateRegion`
/// in the retained canvas, and the retained controls beside their immediate counterparts. A
/// region's state lives in a small class made inside `render`, so each render has its own.
enum ImmediateStories {
  static let all: [ComponentStories] = [layout, button, textField, toggles, values, form, pickers, colors, dates, lists, overlays, animation, images, effects, canvas, navigation, compared]

  private static let widgets = "Sources/ImmediateUI/Widgets/"

  /// A region of a fixed height that fills the canvas's width.
  private static func region(
    height: Float, mode: ImmediateContent.Mode = .onDemand, _ frame: @escaping (ImmediateContext) -> Void
  ) -> UIElement {
    ImmediateRegion(mode: mode, frame: frame).frame(height: height)
  }

  // MARK: Layout

  static let layout = ComponentStories(
    .immediate, "Layout", summary: "vstack, hstack, zstack and box with a style; spacer and divider; rect and circle; text in the theme's roles.",
    source: widgets + "Containers.swift",
    args: [
      ArgType("spacing", .number(0 ... 24, step: 1), .number(8), "The gap between a stack's children."),
      ArgType("padding", .number(0 ... 32, step: 1), .number(12), "The box's padding."),
    ],
    stories: [
      Story("Stacks", layout: .padded),
      Story("Tight", layout: .padded, ["spacing": .number(2), "padding": .number(4)]),
    ],
    render: { args, _ in
      let spacing = args.float("spacing")
      let padding = args.float("padding")
      return region(height: 320) { ui in
        ui.vstack(.spacing(spacing).padding(padding).alignment(.topLeading).fill()) {
          ui.text("Large title", role: .title)
          ui.text("Headline", role: .headline)
          ui.text("Body text in the label colour.")
          ui.text("Footnote in a secondary colour.", role: .footnote, color: .secondaryLabel)
          ui.text("let mono = true", role: .mono)
          ui.divider()
          ui.hstack(.spacing(spacing)) {
            ui.rect(.accent, .frame(width: 48, height: 32).cornerRadius(6))
            ui.circle(.selection, .frame(width: 32, height: 32))
            ui.spacer()
            ui.text("after a spacer", color: .secondaryLabel)
          }
          ui.box(.background(.selection).cornerRadius(8).padding(padding)) {
            ui.text("A box with a background")
          }
          ui.zstack(.frame(width: 120, height: 48)) {
            ui.rect(.accent, .cornerRadius(8))
            ui.text("Over a rect", color: .label)
          }
        }
      }
    },
    snippet: { args in
      """
      ui.vstack(.spacing(\(swiftNumber(args.number("spacing")))).padding(\(swiftNumber(args.number("padding")))).fill()) {
        ui.text("Large title", role: .title)
        ui.divider()
        ui.hstack {
          ui.rect(.accent, .frame(width: 48, height: 32))
          ui.spacer()
          ui.text("after a spacer", color: .secondaryLabel)
        }
      }
      """
    }
  )

  // MARK: Button

  final class ButtonState: @unchecked Sendable {
    var taps = 0
  }

  static let button = ComponentStories(
    .immediate, "Immediate Button", summary: "A button that returns whether it was tapped this frame; a style disables it.",
    source: widgets + "Button.swift",
    args: [
      ArgType("title", .text, .text("Save"), "Its label."),
      ArgType("disabled", .bool, .bool(false), "Greyed, and it takes no clicks."),
    ],
    stories: [
      Story("Default", play: [.click("Save"), .expectAction("tapped Save")]),
      Story("Disabled", ["disabled": .bool(true)]),
    ],
    render: { args, context in
      let state = ButtonState()
      let title = args.string("title")
      let disabled = args.bool("disabled")
      let log = context.action("tapped \(title)")
      return region(height: 80) { ui in
        ui.hstack(.padding(16).spacing(12).alignment(.leading).fill()) {
          if ui.button(ImText(title), .disabled(disabled)) {
            state.taps += 1
            log()
          }
          ui.text("Saved \(state.taps) times", color: .secondaryLabel)
        }
      }
    },
    snippet: { args in
      "if ui.button(\(swiftString(args.string("title")))\(args.bool("disabled") ? ", .disabled()" : "")) { save() }"
    }
  )

  // MARK: Text field

  final class TextState: @unchecked Sendable {
    var text: String
    init(_ text: String) { self.text = text }
  }

  static let textField = ComponentStories(
    .immediate, "Immediate TextField", summary: "One line of editable text with a prompt; it returns true when the text changed.",
    source: widgets + "TextField.swift",
    args: [
      ArgType("label", .text, .text("Name"), "Its label."),
      ArgType("text", .text, .text(""), "The starting text."),
      ArgType("prompt", .text, .text("Required"), "What shows while it is empty."),
    ],
    stories: [Story("Empty"), Story("Filled", ["text": .text("Greeter.swift")])],
    render: { args, _ in
      let state = TextState(args.string("text"))
      let label = args.string("label")
      let prompt = args.string("prompt")
      return region(height: 80) { ui in
        ui.vstack(.padding(16).alignment(.topLeading).fill()) {
          _ = ui.textField(ImText(label), text: &state.text, prompt: ImText(prompt), .frame(width: 320))
        }
      }
    },
    snippet: { args in
      "ui.textField(\(swiftString(args.string("label"))), text: &name, prompt: \(swiftString(args.string("prompt"))))"
    }
  )

  // MARK: Toggles

  final class ToggleState: @unchecked Sendable {
    var wifi = true
    var agree = false
    var caseSensitive = true
    var word = false
  }

  static let toggles = ComponentStories(
    .immediate, "Toggles", summary: "A switch, a checkbox and a chip: each takes an inout Bool and returns whether it flipped.",
    source: widgets + "Controls.swift",
    args: [ArgType("disabled", .bool, .bool(false), "Greyed, and they take no clicks.")],
    stories: [Story("Default", layout: .padded), Story("Disabled", layout: .padded, ["disabled": .bool(true)])],
    render: { args, _ in
      let state = ToggleState()
      let disabled = args.bool("disabled")
      return region(height: 140) { ui in
        ui.vstack(.padding(16).spacing(10).alignment(.topLeading).fill()) {
          ui.toggle("Wi-Fi", isOn: &state.wifi, .disabled(disabled))
          ui.toggle("I agree", isOn: &state.agree, style: .checkbox, .disabled(disabled))
          ui.hstack(.spacing(6)) {
            ui.toggleChip("Aa", isOn: &state.caseSensitive, .disabled(disabled))
            ui.toggleChip("Word", isOn: &state.word, .disabled(disabled))
          }
        }
      }
    },
    snippet: { args in
      "ui.toggle(\"Wi-Fi\", isOn: &wifi)\nui.toggle(\"I agree\", isOn: &agree, style: .checkbox)\nui.toggleChip(\"Aa\", isOn: &caseSensitive)"
        + (args.bool("disabled") ? "\n// each with .disabled()" : "")
    }
  )

  // MARK: Values

  final class ValueState: @unchecked Sendable {
    var volume: Float
    var lives = 3
    var range = 1
    init(volume: Float) { self.volume = volume }
  }

  static let values = ComponentStories(
    .immediate, "Values", summary: "A slider, a stepper, a segmented bar and progress: a value in, the same value out.",
    source: widgets + "Controls.swift",
    args: [
      ArgType("volume", .number(0 ... 1, step: 0.01), .number(0.4), "The slider's starting value."),
      ArgType("progress", .number(0 ... 1, step: 0.01), .number(0.6), "How far along the progress bar is."),
    ],
    stories: [Story("Default", layout: .padded), Story("Empty", layout: .padded, ["volume": .number(0), "progress": .number(0)])],
    render: { args, _ in
      let state = ValueState(volume: args.float("volume"))
      let progress = args.float("progress")
      return region(height: 220) { ui in
        ui.vstack(.padding(16).spacing(12).alignment(.topLeading).fill()) {
          ui.slider("Volume", value: &state.volume, in: 0 ... 1)
          ui.stepper("Lives", value: &state.lives, in: 1 ... 9)
          ui.segmented("Range", selection: &state.range, count: 3) { $0 == 0 ? "Day" : $0 == 1 ? "Week" : "Month" }
          ui.progress(progress)
        }
      }
    },
    snippet: { args in
      """
      ui.slider("Volume", value: &volume, in: 0 ... 1)
      ui.stepper("Lives", value: &lives, in: 1 ... 9)
      ui.segmented("Range", selection: &range, count: 3) { ["Day", "Week", "Month"][$0] }
      ui.progress(\(swiftNumber(args.number("progress"))))  // nil: indeterminate
      """
    }
  )

  // MARK: Form

  final class FormState: @unchecked Sendable {
    var name = ""
    var notify = true
    var volume: Float = 0.5
    var verbose = false
  }

  static let form = ComponentStories(
    .immediate, "Immediate Form", summary: "form, section and formRow group controls the way Settings does; a disclosure hides a few.",
    source: widgets + "Form.swift",
    args: [ArgType("footer", .text, .text("Shown under the section."), "The first section's footer.")],
    stories: [Story("Default", layout: .padded)],
    render: { args, _ in
      let state = FormState()
      let footer = args.string("footer")
      return region(height: 360) { ui in
        ui.form {
          ui.section("General", footer: ImText(footer)) {
            ui.formRow("Name") { _ = ui.textField("Name", text: &state.name, prompt: "Required") }
            ui.formRow { ui.toggle("Notifications", isOn: &state.notify) }
            ui.formRow { ui.slider("Volume", value: &state.volume, in: 0 ... 1) }
          }
          ui.section {
            ui.formRow { ui.disclosure("Advanced") { ui.toggle("Verbose", isOn: &state.verbose) } }
            ui.formRow("Version") { ui.text("1.0", color: .secondaryLabel) }
          }
        }
      }
    },
    snippet: { _ in
      """
      ui.form {
        ui.section("General") {
          ui.formRow("Name") { ui.textField("Name", text: &name, prompt: "Required") }
          ui.formRow { ui.toggle("Notifications", isOn: &notify) }
        }
      }
      """
    }
  )

  // MARK: Pickers

  final class PickerState: @unchecked Sendable {
    var level = 1
  }

  static let pickers = ComponentStories(
    .immediate, "Immediate Picker", summary: "One option out of several: a pop-up button with a menu (arrows, Return, Escape), a segmented bar, or rows under the label.",
    source: widgets + "Pickers.swift",
    args: [
      ArgType("style", .options(["menu", "segmented", "inline"]), .option("menu"), "How the options show."),
      ArgType("label", .text, .text("Level"), "Its label."),
      ArgType("disabled", .bool, .bool(false), "Greyed, and it takes no clicks."),
    ],
    stories: [
      Story("Menu", layout: .padded),
      Story("Open", layout: .padded, play: [.click("Level"), .click("Hard")]),
      Story("Segmented", layout: .padded, ["style": .option("segmented")]),
      Story("Inline", layout: .padded, ["style": .option("inline")]),
    ],
    render: { args, context in
      let state = PickerState()
      let label = args.string("label")
      let disabled = args.bool("disabled")
      let names: [ImText] = ["Easy", "Normal", "Hard"]
      let style: ImmediateContext.PickerStyle = args.option("style") == "segmented" ? .segmented : args.option("style") == "inline" ? .inline : .menu
      let log = context.action("picked", Int.self)
      return region(height: style == .inline ? 160 : 200) { ui in
        ui.form {
          ui.section {
            ui.formRow {
              if ui.picker(ImText(label), selection: &state.level, count: 3, style: style, .disabled(disabled), title: { names[$0] }) {
                log(state.level)
              }
            }
          }
        }
      }
    },
    snippet: { args in
      "ui.picker(\(swiftString(args.string("label"))), selection: &level, count: 3, style: .\(args.option("style"))) { names[$0] }"
    }
  )

  // MARK: Colour

  final class ColorState: @unchecked Sendable {
    var color: float4
    init(_ color: float4) { self.color = color }
  }

  static let colors = ComponentStories(
    .immediate, "Immediate ColorPicker", summary: "A colour well that opens swatches and hue, saturation, brightness and opacity sliders; the colour is written only when it changes.",
    source: widgets + "ColorPicker.swift",
    args: [
      ArgType("selection", .color, .color(float4(0.2, 0.45, 0.9, 1)), "The colour."),  // design: a sample colour, data not UI
      ArgType("supportsOpacity", .bool, .bool(true), "Offer an opacity slider."),
    ],
    stories: [
      Story("Default", layout: .padded),
      Story("Open", layout: .padded, play: [.click("Tint")]),
      Story("Translucent", layout: .padded, ["selection": .color(float4(0.2, 0.45, 0.9, 0.5))]),  // design: a sample colour, data not UI
    ],
    render: { args, context in
      let state = ColorState(args.color("selection"))
      let opacity = args.bool("supportsOpacity")
      let log = context.action("color", float4.self)
      return region(height: 420) { ui in
        ui.form {
          ui.section {
            ui.formRow {
              if ui.colorPicker("Tint", color: &state.color, supportsOpacity: opacity) { log(state.color) }
            }
          }
        }
      }
    },
    snippet: { args in
      "ui.colorPicker(\"Tint\", color: &tint, supportsOpacity: \(args.bool("supportsOpacity")))"
    }
  )

  // MARK: Dates

  final class DateState: @unchecked Sendable {
    var date: Date
    init(_ date: Date) { self.date = date }
  }

  static let dates = ComponentStories(
    .immediate, "Immediate DatePicker", summary: "Pills for the date and the time that open a calendar and hour and minute steppers; graphical shows the calendar inline. Days outside the range cannot be picked.",
    source: widgets + "DatePicker.swift",
    args: [
      ArgType("selection", .date, .date(StoryFixtures.now), "The date and time."),
      ArgType("style", .options(["compact", "graphical"]), .option("compact"), "Pills in popovers, or the calendar in the row."),
      ArgType("limited", .bool, .bool(false), "Only the two weeks around the selection can be picked."),
    ],
    stories: [
      Story("Compact", layout: .padded),
      Story("Calendar open", layout: .padded, play: [.click("Due date")]),
      Story("Time open", layout: .padded, play: [.click("Due time")]),
      Story("Graphical", layout: .padded, ["style": .option("graphical")]),
    ],
    render: { args, context in
      let state = DateState(args.date("selection"))
      let graphical = args.option("style") == "graphical"
      let day: TimeInterval = 86_400
      let range: ClosedRange<Date>? = args.bool("limited") ? state.date.addingTimeInterval(-7 * day)...state.date.addingTimeInterval(7 * day) : nil
      let log = context.action("date", Date.self)
      return region(height: graphical ? 340 : 420) { ui in
        ui.form {
          ui.section {
            ui.formRow {
              if ui.datePicker("Due", date: &state.date, in: range, style: graphical ? .graphical : .compact) { log(state.date) }
            }
          }
        }
      }
    },
    snippet: { args in
      "ui.datePicker(\"Due\", date: &due, style: .\(args.option("style")))"
    }
  )

  // MARK: Lists

  static let lists = ComponentStories(
    .immediate, "Immediate Lists", summary: "ui.list records only the rows in view: 10 000 rows cost as much as the forty a screen shows.",
    source: widgets + "Lists.swift",
    args: [ArgType("count", .number(10 ... 100_000, step: 10), .number(10_000), "How many rows the list has.")],
    stories: [Story("Ten thousand rows", layout: .padded), Story("A few", layout: .padded, ["count": .number(12)])],
    render: { args, _ in
      let count = Int(args.number("count"))
      return region(height: 260) { ui in
        ui.list("rows", count: count, rowHeight: 24, padding: 8, .fill()) { index in
          ui.hstack(.spacing(8)) {
            ui.text("\(index + 1)", role: .monoSmall, color: .secondaryLabel, .frame(width: 56))
            ui.text("Row \(index + 1)")
          }
        }
      }
    },
    snippet: { args in
      "ui.list(\"rows\", count: \(Int(args.number("count"))), rowHeight: 24) { i in\n  ui.text(\"Row \\(i + 1)\")\n}"
    }
  )

  // MARK: Overlays

  final class OverlayState: @unchecked Sendable {
    var showing = false
    var sort = 0
  }

  static let overlays = ComponentStories(
    .immediate, "Overlays", summary: "A popover that opens from a button and a menu of items: glass over the region, closed by a press outside or Escape.",
    source: widgets + "Overlays.swift",
    args: [ArgType("details", .text, .text("Details on popover glass."), "The popover's text.")],
    stories: [
      Story("Popover", layout: .padded, play: [.click("Info")]),
      Story("Menu", layout: .padded),
    ],
    render: { args, _ in
      let state = OverlayState()
      let details = args.string("details")
      return region(height: 220) { ui in
        ui.hstack(.padding(16).spacing(12).alignment(.topLeading).fill()) {
          if ui.button("Info") { state.showing.toggle() }
          ui.popover("info", isPresented: state.showing, onDismiss: { state.showing = false }) { ui.text(ImText(details)) }
          ui.menu("Sort") {
            if ui.menuItem("Name", checked: state.sort == 0) { state.sort = 0 }
            if ui.menuItem("Date", checked: state.sort == 1) { state.sort = 1 }
            ui.menuDivider()
            if ui.menuItem("Size", checked: state.sort == 2, shortcut: "⌘3") { state.sort = 2 }
          }
        }
      }
    },
    snippet: { args in
      """
      if ui.button("Info") { showing.toggle() }
      ui.popover("info", isPresented: showing, onDismiss: { showing = false }) { ui.text(\(swiftString(args.string("details")))) }
      ui.menu("Sort") {
        if ui.menuItem("Name", checked: sort == 0) { sort = 0 }
      }
      """
    }
  )

  // MARK: Animation

  static let animation = ComponentStories(
    .immediate, "Animation", summary: "ui.repeating gives 0 to 1 over a period and keeps the region drawing; an idle region draws nothing. Turn running on to see it.",
    source: widgets + "Animation.swift",
    args: [
      ArgType("running", .bool, .bool(false), "Sweep the bar; off, it holds at position (a running story never lets the canvas go idle)."),
      ArgType("position", .number(0 ... 1, step: 0.01), .number(0.5), "Where the bar rests while not running."),
      ArgType("period", .number(0.5 ... 4, step: 0.1), .number(1.5), "Seconds for one sweep."),
    ],
    stories: [Story("Bar", layout: .padded), Story("Start", layout: .padded, ["position": .number(0)])],
    render: { args, _ in
      let running = args.bool("running")
      let position = args.float("position")
      let period = args.number("period")
      return region(height: 60) { ui in
        let t = running ? ui.repeating(period: period, curve: .easeInOut) : position
        ui.hstack(.padding(16).fill()) {
          ui.rect(.accent, .frame(width: 24 + 200 * t, height: 12).cornerRadius(6))
        }
      }
    },
    snippet: { args in
      "let t = ui.repeating(period: \(swiftNumber(args.number("period"))), curve: .easeInOut)\nui.rect(.accent, .frame(width: 24 + 200 * t, height: 12))"
    }
  )

  // MARK: Images and effects

  static let images = ComponentStories(
    .immediate, "Images", summary: "ui.icon draws a theme icon, ui.image a loaded bitmap or SVG, ui.animatedIcon an animated glyph that plays on its host's hover and holds `active`.",
    source: widgets + "Images.swift",
    args: [
      ArgType("active", .bool, .bool(false), "The animated icons' end state: chevrons turn, the checkmark draws."),
      ArgType("size", .number(8 ... 32, step: 1), .number(16), "The icons' longer side, in points."),
    ],
    stories: [Story("Icons", layout: .padded), Story("Active", layout: .padded, ["active": .bool(true)])],
    render: { args, _ in
      let active = args.bool("active")
      let size = args.float("size")
      return region(height: 120) { ui in
        ui.vstack(.padding(16).spacing(12).fill().alignment(.topLeading)) {
          ui.hstack(.spacing(10)) {
            for icon in [ThemeIcon.folder, .document, .magnifier, .plus, .xmark, .checkmark, .sparkle] {
              ui.icon(icon, size: size, color: .secondaryLabel)
            }
          }
          ui.hstack(.spacing(10)) {
            ui.animatedIcon(.chevronRight, active: active, size: size, color: .secondaryLabel)
            ui.animatedIcon(.checkmark, active: active, size: size, color: .accent)
            ui.animatedIcon(.folder, active: active, size: size, color: .hue(.folder))
            ui.button("Hover me", content: { ui.animatedIcon(.gear, size: size); ui.text("Hover me") })
          }
        }
      }
    },
    snippet: { args in
      "ui.icon(.folder, size: \(swiftNumber(args.number("size"))), color: .secondaryLabel)\nui.animatedIcon(.chevronRight, active: \(args.bool("active")))"
    }
  )

  static let effects = ComponentStories(
    .immediate, "Effects", summary: "Style.shadow and Style.scale draw over a subtree without moving it; ui.transition animates a subtree in and, as a ghost, out.",
    source: widgets + "Transitions.swift",
    args: [
      ArgType("radius", .number(0 ... 24, step: 1), .number(8), "The card's shadow radius."),
      ArgType("scale", .number(0.3 ... 1.5, step: 0.05), .number(1), "The badge's scale."),
      ArgType("shown", .bool, .bool(true), "Whether the row is there: flip it to see it fade and slide."),
    ],
    stories: [Story("Default", layout: .padded), Story("Hidden", layout: .padded, ["shown": .bool(false)])],
    render: { args, _ in
      let radius = args.float("radius")
      let scale = args.float("scale")
      let shown = args.bool("shown")
      return region(height: 150) { ui in
        ui.hstack(.padding(20).spacing(24).fill().alignment(.topLeading)) {
          ui.box(.frame(width: 120, height: 70).background(.controlBackground).cornerRadius(10).shadow(radius: radius, y: radius / 2)) {
            ui.text("Card")
          }
          ui.box(.frame(width: 60, height: 60).background(.accent).cornerRadius(8).scale(scale)) {
            ui.text("Badge", color: .accentForeground)
          }
          ui.vstack(.spacing(6).alignment(.leading)) {
            ui.text("Above")
            if shown {
              ui.transition("row", .opacity.combined(with: .slide)) {
                ui.text("A row that comes and goes", .padding(6).background(.controlBackground).cornerRadius(6))
              }
            }
            ui.text("Below")
          }
        }
      }
    },
    snippet: { args in
      "ui.box(.shadow(radius: \(swiftNumber(args.number("radius")))).scale(\(swiftNumber(args.number("scale"))))) { … }\nif shown { ui.transition(\"row\", .opacity.combined(with: .slide)) { … } }"
    }
  )

  // MARK: Canvas and navigation

  static let canvas = ComponentStories(
    .immediate, "Canvas", summary: "ui.canvas draws vector shapes in its own units: analytic circles, rects and lines, and paths made once by handle; a shape knows when the pointer is on it.",
    source: widgets + "Canvas.swift",
    args: [
      ArgType("progress", .number(0 ... 1, step: 0.01), .number(0.65), "The gauge's trimmed arc."),
      ArgType("turn", .number(0 ... 360, step: 1), .number(30), "The square's rotation, in degrees."),
    ],
    stories: [Story("Gauge", layout: .padded), Story("Empty", layout: .padded, ["progress": .number(0)])],
    render: { args, _ in
      let progress = args.float("progress")
      let turn = args.float("turn")
      return region(height: 120) { ui in
        ui.hstack(.padding(16).spacing(20).fill().alignment(.topLeading)) {
          ui.canvas("Gauge", width: 24, height: 24, .frame(width: 80, height: 80)) { c in
            c.circle(center: float2(12, 12), radius: 10).stroke(.separator, lineWidth: 2)
            c.circle(center: float2(12, 12), radius: 10).stroke(.accent, lineWidth: 2).trim(to: progress).rotation(degrees: -90)
          }
          ui.canvas("Shapes", width: 60, height: 40, .frame(width: 120, height: 80)) { c in
            let dot = c.circle(center: float2(10, 10), radius: 7)
            dot.fill(dot.hovered ? .accent : .secondaryLabel)
            c.rect(origin: float2(24, 4), size: float2(14, 14), cornerRadius: 3).fill(.hue(.purple)).rotation(degrees: turn)
            c.line(from: float2(4, 34), to: float2(56, 26), width: 2, color: .hue(.green))
          }
        }
      }
    },
    snippet: { args in
      "ui.canvas(\"Gauge\", width: 24, height: 24) { c in\n  c.circle(center: float2(12, 12), radius: 10).stroke(.accent, lineWidth: 2).trim(to: \(swiftNumber(args.number("progress")))).rotation(degrees: -90)\n}"
    }
  )

  static let navigation = ComponentStories(
    .immediate, "Navigation stack", summary: "ui.navigationStack records only the top page; the app owns the path, Back and Escape pop it, pages slide.",
    source: widgets + "NavigationStack.swift",
    args: [ArgType("depth", .number(0 ... 2, step: 1), .number(1), "How many pages are pushed over the root.")],
    stories: [Story("Pushed", layout: .padded), Story("Root", layout: .padded, ["depth": .number(0)])],
    render: { args, _ in
      final class Path { var depth = 0 }
      let path = Path()
      path.depth = Int(args.number("depth"))
      return region(height: 180) { ui in
        ui.navigationStack("Pages", depth: path.depth, .fill(), title: { $0 == 0 ? "Library" : "Page \($0)" },
                           onBack: { path.depth -= 1 }) { level in
          ui.vstack(.padding(12).spacing(8).fill().alignment(.topLeading)) {
            ui.text(level == 0 ? "The root page" : "Pushed page \(level)")
            if level < 3, ui.button("Push") { path.depth += 1 }
          }
        }
      }
    },
    snippet: { _ in
      "ui.navigationStack(\"Pages\", depth: path.count, title: { … }, onBack: { path.removeLast() }) { level in … }"
    }
  )

  // MARK: Retained vs Immediate

  static let compared = ComponentStories(
    .immediate, "Retained vs Immediate", summary: "The retained Button, Toggle and Slider on the left, the immediate ones on the right: same labels, same theme.",
    source: widgets + "Controls.swift",
    args: [
      ArgType("isOn", .bool, .bool(true), "The toggles' starting state."),
      ArgType("volume", .number(0 ... 1, step: 0.01), .number(0.6), "The sliders' starting value."),
    ],
    stories: [Story("Side by side", layout: .padded)],
    render: { args, context in
      let state = ToggleState()
      let values = ValueState(volume: args.float("volume"))
      state.wifi = args.bool("isOn")
      let retained = VStack(alignment: .leading, spacing: 12) {
        caption("Retained")
        Button("Save", action: context.action("retained Save")).buttonStyle(.bordered)
        Toggle("Wi-Fi", isOn: context.bool("isOn"))
        Slider("Volume", value: context.number("volume"), in: 0 ... 1)
      }
      let immediate = VStack(alignment: .leading, spacing: 12) {
        caption("Immediate")
        ImmediateRegion { ui in
          ui.vstack(.spacing(12).alignment(.topLeading).fill()) {
            if ui.button("Save") {}
            ui.toggle("Wi-Fi", isOn: &state.wifi)
            ui.slider("Volume", value: &values.volume, in: 0 ... 1)
          }
        }
        .frame(height: 120)
      }
      return HStack(alignment: .top, spacing: 32) { retained.frame(width: 300); immediate.frame(width: 300) }
    },
    snippet: { _ in
      """
      // retained
      Button("Save") { save() }.buttonStyle(.bordered)
      Toggle("Wi-Fi", isOn: $wifi)
      Slider("Volume", value: $volume, in: 0 ... 1)

      // immediate
      ImmediateRegion { ui in
        if ui.button("Save") { save() }
        ui.toggle("Wi-Fi", isOn: &wifi)
        ui.slider("Volume", value: &volume, in: 0 ... 1)
      }
      """
    }
  )
}
