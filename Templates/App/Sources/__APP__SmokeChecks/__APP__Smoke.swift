import Foundation
import MetalGraphicsAutomationProtocol
import MetalGraphicsSmoke

/// __APP__'s main workflows, driven as an agent drives them: by label and through its commands.
/// `swift run __APP__Smoke --build` runs them through MCP; `SmokeTests` runs them in memory.
public enum __APP__Smoke {
  public static let suite = SmokeSuite("__APP__", width: 720, height: 520, scenarios: SmokeScenarios.folder("__APP__"),
                                       stateCommands: ["__app__.inspect"]) { _ in
    Scenario("add and delete a task by label") {
      TypeText(into: "New task", "Buy milk")
      Click("Add")
      Wait(.shown("Buy milk"))
      Click("Delete")
      Wait(.gone("Buy milk"))
    }

    Check("commands add and remove") { s in
      let added = try await s.command("__app__.add", ["title": "From a command"])
      guard let id = added["added"]["id"].number else { throw SmokeFailure("__app__.add returned no id") }
      try await s(Wait(.shown("From a command")))
      try await s.command("__app__.remove", ["id": .number(id)])
      try await s(Wait(.gone("From a command")))
      let count = try await s.command("__app__.inspect")["count"].number
      try expect(count == 0, "a task is left after __app__.remove")
    }

    Scenario("an empty title is refused") {
      command("__app__.add", ["title": "  "]).fails(with: "invalid_argument")
    }
  }
}
