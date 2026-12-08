import BenchKit
import MetalGraphicsLib
import ReactiveUI

/// A stress row of s2: eight static labels, each 100 wide.
@Component
final class BenchStressRow : SingleChildElement {
  let r: Int

  init(row: Int) {
    self.r = row
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: 0) {
      Text(BenchData.label(row: self.r, column: 0)).font(Bench.font).foregroundColor(.secondaryLabel).frame(width: 100, alignment: .leading)
      Text(BenchData.label(row: self.r, column: 1)).font(Bench.font).foregroundColor(.secondaryLabel).frame(width: 100, alignment: .leading)
      Text(BenchData.label(row: self.r, column: 2)).font(Bench.font).foregroundColor(.secondaryLabel).frame(width: 100, alignment: .leading)
      Text(BenchData.label(row: self.r, column: 3)).font(Bench.font).foregroundColor(.secondaryLabel).frame(width: 100, alignment: .leading)
      Text(BenchData.label(row: self.r, column: 4)).font(Bench.font).foregroundColor(.secondaryLabel).frame(width: 100, alignment: .leading)
      Text(BenchData.label(row: self.r, column: 5)).font(Bench.font).foregroundColor(.secondaryLabel).frame(width: 100, alignment: .leading)
      Text(BenchData.label(row: self.r, column: 6)).font(Bench.font).foregroundColor(.secondaryLabel).frame(width: 100, alignment: .leading)
      Text(BenchData.label(row: self.r, column: 7)).font(Bench.font).foregroundColor(.secondaryLabel).frame(width: 100, alignment: .leading)
    }
  }
}

/// s2 and s8: a dot and a bar animating forever over `n` rows of static labels.
@Component
final class RedrawScenario : SingleChildElement {
  @State var running: Bool = false
  @State var stress: [BenchIndex] = (0..<Bench.options.n).map { BenchIndex(id: $0) }

  @UIElementBuilder var body: [UIElement] {
    VStack(alignment: .leading, spacing: 12) {
      Text("Redraw")
        .font(Bench.font)
        .foregroundColor(.label)
      VectorCanvas(width: 312, height: 12) {
        Circle(center: float2(6, 6), radius: 6)
          .fill(.accent)
          .offset(x: self.running ? 300 : 0, y: 0)
          .animation(.linear(1).repeatForever(), value: self.running)
      }
      Rectangle(.accent)
        .frame(width: self.running ? 300 : 0, height: 8)
        .animation(.easeInOut(1.5).repeatForever(), value: self.running)
      ScrollView {
        VList(alignment: .leading, spacing: 2, items: self.stress) { row in
          BenchStressRow(row: row.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .padding(16)
  }

  // Toggled rather than set: on a remount `running` is already true and everything sits at its
  // target, where setting it again would start nothing.
  override func onMount(_ context: UIContext) {
    self.running.toggle()
  }
}
