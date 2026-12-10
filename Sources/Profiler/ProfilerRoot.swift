import Foundation
import MetalGraphicsLib

/// The Profiler window: the title row, the frames and the timeline over the bottom dock on the
/// left, the zone inspector on the right and the status line under both. The attach sheet opens
/// over it. Built on the window's thread; every part follows the session.
final class ProfilerRoot: SessionObserver {
  private let sheet: PresentationElement

  override init() {
    let separator = 0.5 as Float
    let left = VStack(spacing: 0) {
      FramesView()
      Rectangle(.separator).frame(height: separator)
      TimelineView().frame(maxWidth: .infinity, maxHeight: .infinity)
      Rectangle(.separator).frame(height: separator)
      BottomDock().frame(height: BottomDock.height)
    }
    let main = VStack(spacing: 0) {
      TitleRow()
      HStack(spacing: 0) {
        left.frame(maxWidth: .infinity, maxHeight: .infinity)
        Rectangle(.separator).frame(width: separator)
        ZoneInspector().frame(width: ZoneInspector.width)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      Rectangle(.separator).frame(height: separator)
      StatusLine()
    }
    let sheet = main.sheet(isPresented: ProfilerSession.shared.attachSheetOpen)
    sheet.content = { [AttachSheet()] }
    sheet.onIsPresentedChange = { ProfilerSession.shared.setAttachSheet($0) }
    self.sheet = sheet
    super.init()
    self.child = sheet
  }

  override func sessionDidChange(_ context: UIContext) {
    sheet.setIsPresented(ProfilerSession.shared.attachSheetOpen, context)
  }
}
