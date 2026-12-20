import MetalGraphicsCore
import simd

/// A `chatTranscript`'s sizes, as the retained `ChatTranscriptMetrics`.
enum ChatTranscriptSizes {
  static let bottomSlack: Float = 24
  static let jumpInset: Float = 12
  static let jumpPadding = float2(12, 6)
  /// What a row never recorded is taken to be, until it is.
  static let estimate: Float = 80
  /// How far past the view rows are still recorded.
  static let overscan: Float = 300
}

extension ImmediateContext {
  /// A chat's transcript, the retained `ChatTranscript`: `count` rows recorded by `row(i)`, top
  /// to bottom in a scroll view, only those near the view each frame (the others stand in at
  /// their last height, or an estimate until first recorded). It follows the bottom while the
  /// user is at it, so a row that grows (a streaming reply) stays in view, and is kept at the end
  /// of what is laid out that frame; a scroll up unpins it, and a "Jump to latest" button at the
  /// bottom edge pins it again. `chatTranscriptScroll(_:toRow:)` reaches a row never recorded
  /// (it is placed by the rows' heights so far, then recorded and settled on). Rows above the view
  /// are stand-ins of their last height, so nothing there moves the row in view. Give rows ids
  /// that follow their turns if rows are inserted (`ui.id(index:)` is applied by position). Not
  /// in SwiftUI.
  ///
  ///     ui.chatTranscript("chat", count: turns.count) { i in
  ///       ui.chatMessage(role: .assistant, title: "Claude") { ui.markdownText(documents[i]) }
  ///     }
  public func chatTranscript(
    _ id: ImText, count: Int, spacing: Float? = nil, _ style: Style = .none, row: (Int) -> Void
  ) {
    let theme = self.theme
    let spacing = spacing ?? theme.spacing.lg
    let inset = theme.spacing.lg
    self.transcriptScope(id) {
      // The transcript's own state, in a scroll slot of its own: pinned (offset.x), a row it was
      // sent to (offset.y, -1 for none).
      let stateSlot = self.scrolls.slot(for: self.id("transcript.state"), frame: self.frame)
      if self.scrolls.values[stateSlot].flash < 0 {
        self.scrolls.values[stateSlot].flash = 0
        self.scrolls.values[stateSlot].offset = float2(1, -1)
      }
      let scrollSlot = self.scrolls.slot(for: self.id("transcript"), frame: self.frame)
      let view = self.scrolls.values[scrollSlot]
      let bottom = max(0, view.contentSize.y - view.viewport.y)
      var pinned = self.scrolls.values[stateSlot].offset.x > 0
      var target = Int(self.scrolls.values[stateSlot].offset.y)
      // A row it was sent to is held at the top (rows recorded around it change the heights
      // above it) until the wheel moves the view from where it was put.
      let placed = self.scrolls.values[stateSlot].viewport.x
      if target >= 0, placed >= 0, abs(view.offset.y - placed) > 0.5 { target = -1 }
      // The wheel moved it at the start of the frame: off the bottom unpins, back to it pins.
      if view.viewport.y > 0, target < 0 {
        pinned = bottom - view.offset.y <= ChatTranscriptSizes.bottomSlack
      }
      if target >= count { target = -1 }

      self.open(.zstack, Self.fillWidth(style).fill(.vertical).alignment(.bottom), align: float2(0.5, 1))
      self.scrolls.values[scrollSlot].pinsEnd = pinned && target < 0
      self.scroll("transcript", .fill()) {
        self.open(.vstack, Style().fill(.horizontal).spacing(spacing).padding(vertical: inset), align: float2(0, 0))
        let viewport = self.scrollViewport("transcript")
        // What the view shows, in the content's coordinates, with some to spare.
        let low = view.offset.y - ChatTranscriptSizes.overscan
        let high = view.offset.y + max(view.viewport.y, 600) + ChatTranscriptSizes.overscan
        var y = inset
        var targetTop: Float = -1
        for i in 0..<count {
          self.idStack.append(self.id(UInt64(bitPattern: Int64(i))))
          let last = self.lastRect("row")
          let height = last?.w ?? ChatTranscriptSizes.estimate
          let near: Bool
          if i == target {
            near = true
            targetTop = y
          } else if let viewport, let last {
            near = last.y + last.w >= viewport.y - ChatTranscriptSizes.overscan
              && last.y <= viewport.y + viewport.w + ChatTranscriptSizes.overscan
          } else if pinned, target < 0 {
            near = y + height >= (view.contentSize.y > 0 ? view.contentSize.y : .infinity) - max(view.viewport.y, 600) - ChatTranscriptSizes.overscan
              || i >= count - 8
          } else {
            near = y + height >= low && y <= high
          }
          if near {
            self.measured("row", Style().fill(.horizontal)) { row(i) }
          } else {
            self.measuredPlaceholder("row", height: height, Style().fill(.horizontal))
          }
          self.idStack.count -= 1
          y += height + spacing
        }
        self.close()
        if target >= 0 {
          // Sent to a row: placed by the heights so far, and again as they are recorded.
          if abs(self.scrolls.values[scrollSlot].offset.y - targetTop) > 0.5 {
            self.setScrollOffset("transcript", float2(0, targetTop))
          }
          self.scrolls.values[stateSlot].viewport.x = targetTop
          pinned = false
        } else {
          self.scrolls.values[stateSlot].viewport.x = -1
        }
      }
      if !pinned, bottom > 0 {
        var label = Style()
          .padding(horizontal: ChatTranscriptSizes.jumpPadding.x, vertical: ChatTranscriptSizes.jumpPadding.y)
          .glass(.popover).capsule()
        let shadow = theme.shadows.popover
        label = label.shadow(color: shadow.color, radius: shadow.radius, x: shadow.x, y: shadow.y)
        self.box(Style().padding(top: 0, leading: 0, bottom: ChatTranscriptSizes.jumpInset, trailing: 0)) {
          if self.button("Jump to latest", style: .plain, label) {
            pinned = true
            target = -1
            self.setScrollOffset("transcript", float2(0, bottom))
            self.requestFrame()
          }
        }
      }
      self.close()
      self.scrolls.values[stateSlot].offset = float2(pinned ? 1 : 0, Float(target))
    }
  }

  /// Records `body` in the id scope of the transcript `id`.
  private func transcriptScope(_ id: ImText, _ body: () -> Void) {
    self.idStack.append(self.id(id))
    body()
    self.idStack.count -= 1
  }

  /// Whether the transcript `id` follows the bottom, as of its last frame.
  public func chatTranscriptIsPinned(_ id: ImText) -> Bool {
    var pinned = true
    self.transcriptScope(id) {
      let slot = self.scrolls.existing(self.id("transcript.state"))
      if slot >= 0 { pinned = self.scrolls.values[slot].offset.x > 0 }
    }
    return pinned
  }

  /// Sends the transcript `id` to row `index`, its top at the view's top, recorded or not; it
  /// stops following the bottom.
  public func chatTranscriptScroll(_ id: ImText, toRow index: Int) {
    self.transcriptScope(id) {
      let slot = self.scrolls.slot(for: self.id("transcript.state"), frame: self.frame)
      self.scrolls.values[slot].flash = 0
      self.scrolls.values[slot].offset = float2(0, Float(max(index, 0)))
      self.scrolls.values[slot].viewport.x = -1
    }
    self.requestFrame()
  }

  /// Sends the transcript `id` to its bottom, and pins it there.
  public func chatTranscriptScrollToBottom(_ id: ImText) {
    self.transcriptScope(id) {
      let slot = self.scrolls.slot(for: self.id("transcript.state"), frame: self.frame)
      self.scrolls.values[slot].flash = 0
      self.scrolls.values[slot].offset = float2(1, -1)
    }
    self.requestFrame()
  }
}
