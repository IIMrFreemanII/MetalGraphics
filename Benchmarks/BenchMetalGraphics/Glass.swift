import BenchKit
import MetalGraphicsLib
import ReactiveUI

/// A line of up to 4 glass panels.
@Component
final class GlassLine : SingleChildElement {
  @State var cells: [BenchIndex]

  init(line: Int, count: Int) {
    let first = line * 4
    self.cells = (first..<min(first + 4, count)).map { BenchIndex(id: $0) }
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HList(spacing: 16, items: self.cells) { cell in
      Text("Panel \(cell.id)")
        .font(Bench.font)
        .foregroundColor(.label)
        .frame(width: 200, height: 120)
        .glass(.popover, in: .rect(cornerRadius: 16))
    }
  }
}

/// s9: moving stripes under `n` frosted-glass panels.
@Component
final class GlassScenario : SingleChildElement {
  /// Enough stripes to cover the window at both ends of the one-period slide.
  @State var stripes: [BenchIndex] = (0..<44).map { BenchIndex(id: $0) }
  @State var lines: [BenchIndex] = (0..<((Bench.options.n + 3) / 4)).map { BenchIndex(id: $0) }
  @State var moving: Bool = false

  @UIElementBuilder var body: [UIElement] {
    ZStack(alignment: .topLeading) {
      HList(spacing: 0, items: self.stripes) { stripe in
        Rectangle(.bench(BenchData.color(hue: stripe.id % 2 == 0 ? 0.6 : 0.1)))
          .frame(width: 24, height: 680)
      }
      .offset(x: self.moving ? 0 : -48, y: 0)
      .animation(.linear(0.8).repeatForever(autoreverses: false), value: self.moving)
      .frame(width: 960, height: 680, alignment: .topLeading)
      .clipped()
      VList(alignment: .leading, spacing: 16, items: self.lines) { line in
        GlassLine(line: line.id, count: Bench.options.n)
      }
      .padding(16)
    }
  }

  override func onMount(_ context: UIContext) {
    self.moving.toggle()
  }
}
