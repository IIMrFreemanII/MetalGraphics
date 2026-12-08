extension ImmediateContext {
  /// How a button is drawn: the retained `Button`'s styles. Nested, as `PickerStyle` is, so an
  /// app importing both UIs never meets two `ButtonStyle`s.
  public enum ButtonStyle: UInt8, Sendable, BitwiseCopyable {
    /// A control-background fill with a hairline border: the default.
    case bordered
    /// The accent fill with the accent's foreground: the one action a surface leads with.
    case borderedProminent
    /// Text only, with a hover highlight.
    case borderless
    /// Text only, no highlight.
    case plain
  }

  /// What a button does, which tints it: the retained `ButtonRole`.
  public enum ButtonRole: UInt8, Sendable, BitwiseCopyable {
    /// Removes or discards something: drawn in the destructive colour.
    case destructive
    /// Dismisses without acting: a sheet's or an alert's Cancel.
    case cancel
  }
}
