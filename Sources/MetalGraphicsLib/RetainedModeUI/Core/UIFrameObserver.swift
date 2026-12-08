/// Something that hears of every frame's update, after hit-testing, animation and layout, with
/// the frame's input: see `UIContext.addFrameObserver`.
public protocol UIFrameObserver: AnyObject {
  func frameDidUpdate(_ input: Input, _ context: UIContext)
}
