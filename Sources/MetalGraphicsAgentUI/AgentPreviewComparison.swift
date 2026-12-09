import AppKit
import MetalGraphicsLib
import simd

/// Both renders are sized to the same frame. The foreground slice reports a narrower width
/// to its clip without scaling its image, keeping the scene aligned at every slider position.
public final class AgentPreviewComparison: SingleChildElement {
  private let slider = Slider("Comparison", value: 0.5)
  private let afterLabel = Text("After").font(.caption).foregroundColor(.secondaryLabel)
  private let afterImage = SingleChildElement()
  private let beforeSlice: PreviewSlice
  private weak var context: UIContext?

  public init(before: NSImage, after: NSImage) {
    beforeSlice = PreviewSlice(image: Image(nsImage: before).resizable())
    super.init()
    afterImage.child = Image(nsImage: after).resizable()

    let spacing = Theme.current.spacing
    let wipe = PreviewBounds()
    wipe.child = ZStack(alignment: .topLeading) {
      afterImage
      beforeSlice.clipped()
    }
    child = VStack(alignment: .leading, spacing: spacing.xxs) {
      HStack(spacing: spacing.xs) {
        Text("Before").font(.caption).foregroundColor(.secondaryLabel)
        Spacer()
        afterLabel
      }
      wipe
      slider
    }.frame(maxWidth: PreviewBounds.width, alignment: .leading)

    slider.onValueChange = { [weak self] value in
      guard let self, let context else { return }
      slider.setValue(value, context)
      beforeSlice.fraction = Float(value)
      context.invalidate(.layout)
    }
  }

  public func updateAfter(_ image: NSImage, _ context: UIContext) {
    afterImage.setChild(Image(nsImage: image).resizable(), context)
  }

  public func setUndone(_ undone: Bool, _ context: UIContext) {
    afterLabel.setText(undone ? "After · Before undo" : "After", context)
  }

  public override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
    super.unmount(context)
  }
}

private final class PreviewBounds: SingleChildElement {
  static let width: Float = 320
  private static let aspectRatio: Float = 640 / 400

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    let width = min(Self.width, proposal.width ?? Self.width)
    return float2(width, width / Self.aspectRatio)
  }

  override func calcSize(_ proposal: ProposedSize) -> float2 {
    let size = sizeThatFits(proposal)
    _ = child?.layoutSize(ProposedSize(size))
    return size
  }
}

private final class PreviewSlice: SingleChildElement {
  var fraction: Float = 0.5
  private var sliceSize: float2 = .zero

  init(image: Image) {
    super.init()
    child = image
  }

  override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    let full = super.sizeThatFits(proposal)
    return float2(full.x * fraction, full.y)
  }

  override func calcSize(_ proposal: ProposedSize) -> float2 {
    let full = super.calcSize(proposal)
    sliceSize = float2(full.x * fraction, full.y)
    return sliceSize
  }

  override func getSize() -> float2 { sliceSize }
}
