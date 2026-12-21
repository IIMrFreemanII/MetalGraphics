import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// The Agent app: its window with no app connected (headless sessions serve no link), its own
/// commands, and the chat commands answering for the idle session.
public enum AgentAppSmoke {
  public static let suite = SmokeSuite("Agent", width: 980, height: 760, scenarios: SmokePaths.scenarios("Agent"), stateCommands: ["agent.status"]) { _ in
    Check("window and status") { s in
      try await s(Wait(.shown("Agent")))
      let status = try await s.command("agent.status")
      try expect(status["phase"].string != nil && status["status"].string != nil, "agent.status: \(status.compact)")
      try expect(status["connections"].array?.isEmpty == true, "agent.status connections: \(status.compact)")
    }

    Scenario("apps in packages of their own") {
      Expect(.shown("Add App Folder…"))
      command("agent.apps.add", ["folder": "/nonexistent-agent-app-folder"]).fails(with: "no_package")
      command("agent.apps.forget", ["app": "NoSuchApp"])
    }

    Check("apps and chat commands") { s in
      let apps = try await s.command("agent.apps")
      try expect(apps["apps"].array != nil, "agent.apps: \(apps.compact)")
      let launchable = try await s.command("agent.launchable")
      let names = (launchable["apps"].array ?? []).compactMap { $0["app"].string }
      try expect(["Storybook", "ImmediateStorybook", "Demo"].allSatisfy(names.contains), "agent.launchable: \(launchable.compact)")
      // AIStudio, when its folder is beside the library, builds with its own script (xcodebuild).
      if let aiStudio = launchable["apps"].array?.first(where: { $0["app"].string == "AIStudio" }) {
        try expect(aiStudio["build"].array?.first?.string == "scripts/build-app.sh"
                     && aiStudio["executable"].string?.hasSuffix("build/AIStudio.app/Contents/MacOS/AIStudio") == true,
                   "agent.launchable AIStudio: \(aiStudio.compact)")
      }
      let chat = try await s.command("chat.inspect")
      try expect(chat["chatID"].string != nil, "chat.inspect: \(chat.compact)")
      do {
        _ = try await s.command("agent.connect", ["app": "NoSuchApp"])
        throw SmokeFailure("agent.connect to a missing app did not fail")
      } catch let error as SmokeFailure where error.message.contains("did not fail") {
        throw error
      } catch {}
      do {
        _ = try await s.command("chat.attach", ["app": "Nope"])
        throw SmokeFailure("chat.attach of an app that is not connected did not fail")
      } catch let error as SmokeFailure where error.message.contains("did not fail") {
        throw error
      } catch {}
      do {
        _ = try await s.command("agent.disconnect", ["app": "Nope"])
        throw SmokeFailure("agent.disconnect of an app that is not connected did not fail")
      } catch let error as SmokeFailure where error.message.contains("did not fail") {
        throw error
      } catch {}
    }

    Check("sweeps need a connection") { s in
      do {
        _ = try await s.command("agent.sweeps")
        throw SmokeFailure("agent.sweeps with no app connected did not fail")
      } catch let error as SmokeFailure where error.message.contains("did not fail") {
        throw error
      } catch {}
      do {
        _ = try await s.command("agent.sweep.start", ["template": "everything"])
        throw SmokeFailure("agent.sweep.start with no app connected did not fail")
      } catch let error as SmokeFailure where error.message.contains("did not fail") {
        throw error
      } catch {}
    }
  }
}
