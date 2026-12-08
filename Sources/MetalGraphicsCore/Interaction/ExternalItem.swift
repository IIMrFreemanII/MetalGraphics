import AppKit
import Foundation
import simd

/// Something that came into the app from outside it, by a drop from Finder or another app or by
/// a paste: what `.dropDestination(for: ExternalItem.self)` and `TextEditor.onPasteItems` receive.
///
/// Read from the pasteboard on the main thread (`ExternalItem.read`), where the pasteboard
/// belongs, and posted to the window's thread as plain values.
public enum ExternalItem: Sendable, Equatable {
  /// A file, of any type, by its URL.
  case file(URL)
  /// An image, as PNG data: a TIFF or any other pasteboard image is converted before it is posted.
  case image(Data)
}

/// What an external drag or paste is made of, as the window's thread routes it. One drag is a
/// run of `drag`s, ended by `ended` or by a `drop`.
package enum ExternalDragEvent: Sendable {
  case drag(float2, [ExternalItem])
  case ended
  case drop(float2, [ExternalItem])
}

/// The payload of the `DragSession` an external drag makes, so a destination of `ExternalItem`
/// takes the items and no in-app payload is mistaken for them.
package struct ExternalPayload {
  package init(items: [ExternalItem]) {
    self.items = items
  }

  package let items: [ExternalItem]
}

/// An element that takes pasted items: the focused one gets `pasteItems` events.
package protocol ExternalPasteReceiving: AnyObject {
  /// Returns whether it took them.
  func receivePaste(_ items: [ExternalItem]) -> Bool
}

extension ExternalItem {
  /// The pasteboard types a view registers to take drops of.
  static package let pasteboardTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]

  /// The files on `pasteboard`; or, with none, its image as PNG. Files win because Finder puts
  /// an icon image beside them. Main thread only. Empty when there is neither.
  static package func read(from pasteboard: NSPasteboard) -> [ExternalItem] {
    let urls = pasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
    ) as? [URL] ?? []
    if !urls.isEmpty {
      return urls.map { .file($0) }
    }
    if let png = pasteboard.data(forType: .png) {
      return [.image(png)]
    }
    if let tiff = pasteboard.data(forType: .tiff), let png = Self.png(fromTIFF: tiff) {
      return [.image(png)]
    }
    return []
  }

  private static func png(fromTIFF data: Data) -> Data? {
    NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
  }
}
