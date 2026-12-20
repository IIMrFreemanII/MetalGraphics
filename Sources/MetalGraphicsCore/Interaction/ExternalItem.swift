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
  /// Plain text, dropped with neither a file nor an image: what a `.draggable` string carries
  /// out of another MetalGraphics view (a row of one panel dropped on another). Drops only; a
  /// paste of text goes to the focused text as text.
  case text(String)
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
  static package let pasteboardTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, .string]

  /// The files on `pasteboard`; or, with none, its image as PNG; or, with `text` and neither, its
  /// string. Files win because Finder puts an icon image beside them. Main thread only. Empty
  /// when there is none of them.
  static package func read(from pasteboard: NSPasteboard, text: Bool = false) -> [ExternalItem] {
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
    if text, let string = pasteboard.string(forType: .string), !string.isEmpty {
      return [.text(string)]
    }
    return []
  }

  private static func png(fromTIFF data: Data) -> Data? {
    NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
  }
}

/// What a drag carries out of its window: to an AppKit or SwiftUI view beside the tree, or to
/// another app (Finder takes a file, a text field takes text). SwiftUI's `.draggable` does the
/// same with a `Transferable` payload.
public enum DragExportItem: Sendable, Equatable {
  /// A file, written to the pasteboard as its URL.
  case file(URL)
  /// Text, as a plain string.
  case text(String)
}

/// A drag payload that can leave its window. `.draggable(payload)` starts a drag inside the
/// tree; once the pointer leaves the window's view with the button still down, a payload that is
/// `DragExportable` goes on as an AppKit drag carrying `dragExportItems`, and the drag inside the
/// tree ends without a drop. Other payloads stay inside the tree.
///
/// A file `URL` and a `String` are exportable; so is an array of exportable values.
public protocol DragExportable {
  /// What the AppKit drag carries. Empty: nothing leaves the window.
  var dragExportItems: [DragExportItem] { get }
}

extension URL: DragExportable {
  /// A file URL as the file; any other URL as its text.
  public var dragExportItems: [DragExportItem] {
    [self.isFileURL ? .file(self) : .text(self.absoluteString)]
  }
}

extension String: DragExportable {
  public var dragExportItems: [DragExportItem] { [.text(self)] }
}

extension Array: DragExportable where Element: DragExportable {
  public var dragExportItems: [DragExportItem] { self.flatMap(\.dragExportItems) }
}

/// The drag a window's content would hand to AppKit if the pointer left the view now: nil
/// items for none. `sequence` changes with each drag that starts or ends, so the renderer
/// compares one integer per frame and posts the items only when it changed.
public struct DragExportState: Sendable {
  public var sequence: Int
  public var items: [DragExportItem]?

  public init(sequence: Int = 0, items: [DragExportItem]? = nil) {
    self.sequence = sequence
    self.items = items
  }
}
