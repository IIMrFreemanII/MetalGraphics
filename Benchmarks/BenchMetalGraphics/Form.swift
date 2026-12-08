import BenchKit
import MetalGraphicsLib
import ReactiveUI

/// A field of s7's form: label, value box and wrapping hint.
@Component
final class BenchFieldView : SingleChildElement {
  private static let hintFont = TextFont.system(size: 12)
  let field: BenchFormSection.Field

  init(field: BenchFormSection.Field) {
    self.field = field
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HStack(alignment: .top, spacing: 12) {
      Text(self.field.label)
        .font(Bench.font)
        .foregroundColor(.secondaryLabel)
        .frame(width: 100, alignment: .leading)
      Text(self.field.value)
        .font(Bench.font)
        .foregroundColor(.label)
        .padding(Inset(vertical: 4, horizontal: 8))
        .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
        .border(.separator, width: 1, in: .rect(cornerRadius: 6))
      Text(self.field.hint)
        .font(Self.hintFont)
        .foregroundColor(.secondaryLabel)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// A section: its title, then its fields.
@Component
final class BenchSectionView : SingleChildElement {
  let title: String
  @State var fields: [BenchFormSection.Field]

  init(section: BenchFormSection) {
    self.title = section.title
    self.fields = section.fields
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    VStack(alignment: .leading, spacing: 8) {
      Text(self.title)
        .font(.system(.headline))
        .foregroundColor(.label)
      VList(alignment: .leading, spacing: 8, items: self.fields) { field in
        BenchFieldView(field: field)
      }
    }
  }
}

/// s7: the form in a scroll view, never scrolled; the driver resizes the window.
@Component
final class FormScenario : SingleChildElement {
  @State var sections: [BenchFormSection] = BenchData.form(elements: Bench.options.n)

  @UIElementBuilder var body: [UIElement] {
    ScrollView {
      VList(alignment: .leading, spacing: 16, items: self.sections) { section in
        BenchSectionView(section: section)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
    }
  }
}
