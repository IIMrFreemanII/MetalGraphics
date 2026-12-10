import Foundation
import MetalGraphicsLib

/// The Profiler window: the title row (the header, which also says what the status line used
/// to), then a dock of the frames and the timeline over the bottom tabs on the left and the zone
/// inspector on the right (`ProfilerDock`, resizable). The attach sheet opens over it. Built on the window's thread; every part follows the session.
final class ProfilerRoot: SessionObserver {
  private let sheet: PresentationElement

  override init() {
    let main = VStack(spacing: 0) {
      TitleRow()
      // The timeline, the tabs and the inspector, resized by the sashes between them.
      DockArea(ProfilerDock.space, host: ProfilerDock.host).frame(maxWidth: .infinity, maxHeight: .infinity)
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
