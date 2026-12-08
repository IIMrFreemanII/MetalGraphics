import BenchKit
import MetalGraphicsLib
import ReactiveUI

/// s10's flip clock: which second the driver is in, read by every row.
@Model
final class RichModel {
  static let shared = RichModel()

  var second: Int = 0
}

/// A row of s10: an animated chevron, a title and a detail on a card with a soft shadow, that
/// fades and slides when it is inserted or removed.
@Component
final class BenchRichRow : SingleChildElement {
  @Bindable let model: RichModel = .shared
  let row: BenchRow

  init(row: BenchRow) {
    self.row = row
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: Float(BenchSpec.rowSpacing)) {
      AnimatedIcon(.chevronRight, active: BenchSpec.richActive(id: self.row.id, second: self.model.second))
        .foregroundColor(.secondaryLabel)
        .frame(width: Float(BenchSpec.richIconSize), height: Float(BenchSpec.richIconSize))
      Text(self.row.title)
        .font(Bench.font)
        .foregroundColor(.label)
        .frame(width: 120, alignment: .leading)
      Text(self.row.detail)
        .font(Bench.font)
        .foregroundColor(.secondaryLabel)
    }
    .padding(.horizontal, Float(BenchSpec.richInset))
    .frame(
      maxWidth: .infinity, minHeight: Float(BenchSpec.richRowHeight), maxHeight: Float(BenchSpec.richRowHeight),
      alignment: .leading
    )
    .background(.controlBackground, in: .rect(cornerRadius: Float(BenchSpec.richCornerRadius)))
    .shadow(radius: Float(BenchSpec.richShadowRadius), y: Float(BenchSpec.richShadowY))
    // `.slide` as the immediate and SwiftUI twins draw it: in from the leading edge by the row's
    // own width, out past the trailing one.
    .transition(
      .asymmetric(
        insertion: .opacity.combined(with: .move(float2(-Float(Self.slide), 0))),
        removal: .opacity.combined(with: .move(float2(Float(Self.slide), 0)))
      )
    )
  }

  /// The row's width: the window less the list's padding.
  private static var slide: Double { BenchSpec.windowWidth - 2 * BenchSpec.padding }
}

/// s10: a keyed list of rows; every `richEditPeriod` the driver removes one and inserts one,
/// animated, and the chevrons of one row in ten flip every second.
@Component
final class RichScenario : SingleChildElement {
  @State var rows: [BenchRow] = BenchData.rows(Bench.options.n)
  private var script = RichScript(initialCount: Bench.options.n)

  @UIElementBuilder var body: [UIElement] {
    ScrollView {
      VList(alignment: .leading, spacing: Float(BenchSpec.richSpacing), items: self.rows) { row in
        BenchRichRow(row: row)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
    }
  }

  func step(tick: Int) {
    if tick % Int(BenchSpec.richFlipPeriod * BenchSpec.ticksPerSecond) == 0 {
      RichModel.shared.second = BenchSpec.richSecond(tick: tick)
    }
    guard BenchSpec.richEdits(tick: tick) else { return }
    let edit = self.script.next(count: self.rows.count)
    withAnimation(.easeInOut(Float(BenchSpec.richTransition))) {
      if edit.remove < self.rows.count { self.removeRows(at: edit.remove) }
      self.insertRows(edit.row, at: min(edit.insert, self.rows.count))
    }
  }
}
