import AppKit
import BenchKit
import CoreText
import SwiftUI

/// The command line's options, read once.
let benchOptions = BenchOptions.fromCommandLine()

/// The rows of the row scenarios, made once.
let benchRows = BenchData.rows(benchOptions.n)

extension Color {
  init(_ color: BenchColor) { self.init(red: color.red, green: color.green, blue: color.blue) }
  static func bench(hue: Double) -> Color { Color(BenchData.color(hue: hue)) }
}

extension Font {
  static let bench = Font.custom("JetBrains Mono", size: BenchSpec.fontSize)
}

/// Registers the JetBrains Mono files the library bundles, for this process.
func registerBenchFonts() {
  let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let folder = root.appendingPathComponent("Sources/MetalGraphicsCore/Resources/Fonts")
  let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
  for url in files where url.pathExtension == "ttf" {
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
  }
}

/// What the first window's content does once, when it appears.
@MainActor
enum BenchMount {
  private static var done = false

  /// Attaches the main thread's probe (with the scenario's `step`) and waits for the first frame.
  /// Only the first call does anything.
  static func first(step: ((Int) -> Void)?) {
    guard !done else { return }
    done = true
    if !benchOptions.quiet.isQuiet { NSApp.activate() }
    guard let run = BenchRun.current else { return }
    run.attachProbe(name: "main", role: .ui, step: step)
    // After Core Animation's commit observer: the first frame is on its way to the screen.
    let observer = CFRunLoopObserverCreateWithHandler(
      nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max
    ) { _, _ in
      BenchRun.current?.firstFrameDrawn()
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }
}

/// One row of the row scenarios.
struct RowView: View, Equatable {
  let row: BenchRow

  var body: some View {
    HStack(spacing: BenchSpec.rowSpacing) {
      RoundedRectangle(cornerRadius: 3)
        .fill(Color.bench(hue: row.hue))
        .frame(width: BenchSpec.swatchSize, height: BenchSpec.swatchSize)
      Text(row.title)
        .frame(width: 120, alignment: .leading)
      Text(row.detail)
        .foregroundStyle(.secondary)
    }
    .frame(height: BenchSpec.rowHeight)
  }
}
