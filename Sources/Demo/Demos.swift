import MetalGraphicsLib
import ReactiveUI

enum DemoPage : String, Identifiable, CaseIterable {
  case conditional
  case list
  case text
  case layout
  case animation
  case image
  case vector
  case scroll
  case containers
  case grids
  case shapes
  case glass
  case table
  case keyboard
  case form
  case dragDrop
  case pointer
  case navigation
  case modals
  case redraw
  case frameStats
  case windows
  case docking
  case codeEditor
  case markdown
  case console
  case immediate

  var id: Self { self }

  var title: String {
    switch self {
    case .conditional: "Conditional"
    case .list: "List"
    case .text: "Text"
    case .layout: "Layout"
    case .animation: "Animation"
    case .image: "Image"
    case .vector: "Vector"
    case .scroll: "Scroll"
    case .containers: "Containers"
    case .grids: "Grids"
    case .shapes: "Shapes"
    case .glass: "Glass"
    case .table: "Table"
    case .keyboard: "Keyboard"
    case .form: "Form"
    case .dragDrop: "Drag & Drop"
    case .pointer: "Pointer"
    case .navigation: "Navigation"
    case .modals: "Modals"
    case .redraw: "Redraw"
    case .frameStats: "Frame Stats"
    case .windows: "Windows"
    case .docking: "Docking"
    case .codeEditor: "Code Editor"
    case .markdown: "Markdown"
    case .console: "Console"
    case .immediate: "Immediate"
    }
  }

  func make() -> UIElement {
    switch self {
    case .conditional: ConditionalDemo()
    case .list: ListDemo()
    case .text: TextDemo()
    case .layout: LayoutDemo()
    case .animation: AnimationDemo()
    case .image: ImageDemo()
    case .vector: VectorDemo()
    case .scroll: ScrollDemo()
    case .containers: ContainersDemo()
    case .grids: GridsDemo()
    case .shapes: ShapesDemo()
    case .glass: GlassDemo()
    case .table: TableDemo()
    case .keyboard: KeyboardDemo()
    case .form: FormDemo()
    case .dragDrop: DragDropDemo()
    case .pointer: PointerDemo()
    case .navigation: NavigationDemo()
    case .modals: ModalDemo()
    case .redraw: RedrawDemo()
    case .frameStats: FrameStatsDemo()
    case .windows: WindowsDemo()
    case .docking: DockingDemo()
    case .codeEditor: CodeEditorDemo()
    case .markdown: MarkdownEditorDemo()
    case .console: ConsoleDemo()
    case .immediate: ImmediateRegionDemo()
    }
  }
}

// Every demo in a sidebar, the selected one in the detail column under its title. The demos
// are components, which a body cannot hold (F4); a navigation destination can, since its closure
// is armed like a handler rather than parsed.
@Component
final class Demos : SingleChildElement {
  // Restored from the window's storage, so a hot reload or a relaunch reopens the demo each
  // window was on, and a new window opens on the one last picked in any.
  static let selectedKey = "Demos.selected"

  let scene: WindowScene

  @State var selected: DemoPage
  @State var demos: [DemoPage] = DemoPage.allCases

  init(scene: WindowScene) {
    self.scene = scene
    self.selected = scene.storage.value(Demos.selectedKey, default: DemoPage.text)
    super.init()
    DemoWindows.shared.register(self, window: scene.id, sceneID: scene.sceneID, page: self.selected)
  }

  /// Shows `page`: the write a sidebar link makes through its selection binding, and what
  /// `demo.selectPage` calls, on this window's thread.
  func select(_ page: DemoPage) {
    self.selected = page
  }

  @UIElementBuilder var body: [UIElement] {
    NavigationSplitView(selection: $selected) {
      SidebarTitle("Demos")
      ScrollView(.vertical) {
        VList(alignment: .leading, spacing: 0, items: self.demos) { demo in
          NavigationLink(demo.title, value: demo)
        }
        .font(.system(size: 13))
      }
      .navigationDestination(for: DemoPage.self) { demo in
        // Built each time a demo is selected, the restored one included: the one place every
        // selection passes through, so it is saved here.
        self.scene.storage.set(demo, for: Demos.selectedKey)
        DemoWindows.shared.note(demo, window: self.scene.id)
        return demo.make()
          .padding(demo.fillsPage ? 0 : 12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .navigationTitle(demo.title)
          .navigationBackground(demo.fillsPage ? .groupedBackground : .contentBackground)
      }
    } detail: {
      Text("Select a demo")
    }
  }
}

extension DemoPage {
  /// Drawn edge to edge on a background of its own, as a form is: no padding around it.
  var fillsPage: Bool { self == .form }
}
