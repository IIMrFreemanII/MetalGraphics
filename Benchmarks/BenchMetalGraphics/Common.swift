import BenchKit
import Foundation
import MetalGraphicsLib
import ReactiveUI

/// What every scenario shares: the options, the data's colours, and the type.
enum Bench {
  /// The run's options; read on the window threads once the run has started.
  static var options: BenchOptions { BenchRun.current!.options }
  static let font = TextFont.system(size: Float(BenchSpec.fontSize))
}

extension float4 {
  /// A `BenchData` colour as an opaque `float4`.
  static func bench(_ color: BenchColor) -> float4 {
    float4(Float(color.red), Float(color.green), Float(color.blue), 1)
  }
}

/// An item that is only an index: a list's rows, or a line of cells.
struct BenchIndex : Identifiable {
  let id: Int
}

/// Counts windows in mount order, from any window's thread.
enum BenchWindows {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var count = 0

  static func next() -> Int {
    self.lock.lock()
    defer { self.lock.unlock() }
    self.count += 1
    return self.count
  }
}

/// The root of every window: attaches the window thread's probe once its content is mounted,
/// and applies the variant. `step` runs from the probe's run-loop timer, outside a frame, on the
/// window's thread; the window is woken after it, since writing state there invalidates the tree
/// but does not resume a window whose display link paused for being idle.
final class BenchRoot : SingleChildElement {
  private let step: ((UIContext, Int) -> Void)?
  private var attached = false

  init(_ content: UIElement, step: ((UIContext, Int) -> Void)? = nil) {
    self.step = step
    super.init()
    self.child = content
  }

  override func onMount(_ context: UIContext) {
    guard !self.attached, let run = BenchRun.current else { return }
    self.attached = true
    let executor = ThreadState.current.executor
    let options = run.options
    switch options.variant {
    case "":
      break
    case "full":
      if let graphics = context.graphics {
        graphics.partialRendering = false
      } else {
        // The first mount can come before the first frame, when there is no renderer yet.
        nonisolated(unsafe) let context = context
        executor.post { context.graphics?.partialRendering = false }
      }
      run.note("partial rendering off")
    case "lazy" where options.scenario == .staticTree:
      break
    default:
      run.note("variant \(options.variant) is SwiftUI's; drew the default")
    }
    let k = BenchWindows.next()
    let step = self.step
    _ = run.attachProbe(name: "window-\(k)", role: .ui, step: step.map { step in
      { tick in
        step(context, tick)
        executor.post {}
      }
    })
  }
}
