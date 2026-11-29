import Foundation
import Testing
@testable import HerdrKit

@Suite struct ClaudeKeybindingsTests {
    /// A file as Claude Code's keybindings skill writes it, Shift-Tab given to a command.
    static let effortCycle = """
    {
      "$schema": "https://www.schemastore.org/claude-code-keybindings.json",
      "$docs": "https://code.claude.com/docs/en/keybindings",
      "bindings": [
        {
          "context": "Chat",
          "bindings": {
            "meta+enter": "chat:queueSubmit",
            "shift+tab": "command:effort-cycle"
          }
        }
      ]
    }

    """

    private func json(_ text: String) -> JSON? { try? JSON(text: text) }

    @Test func modeKeyAndShiftTabJob() {
        #expect(ClaudeKeybindings.cycleMode(nil) == "shift+tab")
        #expect(ClaudeKeybindings.shiftTabJob(nil) == nil)
        let taken = json(Self.effortCycle)
        #expect(ClaudeKeybindings.cycleMode(taken) == nil)
        #expect(ClaudeKeybindings.shiftTabJob(taken) == "command:effort-cycle")
        let unbound = json(#"{"bindings":[{"context":"Chat","bindings":{"shift+tab":null}}]}"#)
        #expect(ClaudeKeybindings.cycleMode(unbound) == nil)
        #expect(ClaudeKeybindings.shiftTabJob(unbound) == "")
        let moved = json(#"{"bindings":[{"context":"Chat","bindings":{"shift+tab":null,"meta+m":"chat:cycleMode"}}]}"#)
        #expect(ClaudeKeybindings.cycleMode(moved) == "meta+m")
        // Other contexts don't count.
        let elsewhere = json(#"{"bindings":[{"context":"Confirmation","bindings":{"shift+tab":"confirm:no"}}]}"#)
        #expect(ClaudeKeybindings.cycleMode(elsewhere) == "shift+tab")
    }

    @Test func addsALineToTheChatBlock() throws {
        let out = try #require(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: Self.effortCycle))
        #expect(out == Self.effortCycle.replacingOccurrences(of: "\"bindings\": {\n", with: "\"bindings\": {\n        \"ctrl+x m\": \"chat:cycleMode\",\n"))
        let after = json(out)
        #expect(ClaudeKeybindings.cycleMode(after) == "ctrl+x m")
        #expect(ClaudeKeybindings.shiftTabJob(after) == "command:effort-cycle")
    }

    @Test func freeKeyAvoidsTheFilesOwn() {
        #expect(ClaudeKeybindings.freeModeKey(json(Self.effortCycle)) == "ctrl+x m")
        let used = json(#"{"bindings":[{"context":"Chat","bindings":{"ctrl+x m":"chat:stash"}}]}"#)
        #expect(ClaudeKeybindings.freeModeKey(used) == "ctrl+x ctrl+p")
    }

    @Test func newFileWhenThereIsNone() throws {
        for text in [nil, "", "  \n"] as [String?] {
            let out = try #require(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: text))
            let parsed = json(out)
            #expect(ClaudeKeybindings.cycleMode(parsed) == "ctrl+x m")
            #expect(parsed?["$schema"]?.string == "https://www.schemastore.org/claude-code-keybindings.json")
        }
    }

    @Test func blockOfItsOwnWithoutAChatBlock() throws {
        let text = """
        {
          "bindings": [
            {
              "context": "Global",
              "bindings": { "ctrl+t": null }
            }
          ]
        }
        """
        let out = try #require(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: text))
        #expect(out.contains("""
          "bindings": [
            { "context": "Chat", "bindings": { "ctrl+x m": "chat:cycleMode" } },
            {
        """))
        let parsed = json(out)
        #expect(ClaudeKeybindings.cycleMode(parsed) == "ctrl+x m")
        #expect(parsed?["bindings"]?[1]?["bindings"]?["ctrl+t"] == .null)
    }

    @Test func compactAndEmptyShapes() throws {
        let compact = #"{"bindings":[{"context":"Chat","bindings":{"shift+tab":"chat:stash"}}]}"#
        let a = try #require(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: compact))
        #expect(a == #"{"bindings":[{"context":"Chat","bindings":{"ctrl+x m": "chat:cycleMode", "shift+tab":"chat:stash"}}]}"#)
        let emptyChat = #"{"bindings":[{"context":"Chat","bindings":{}}]}"#
        let b = try #require(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: emptyChat))
        #expect(ClaudeKeybindings.cycleMode(json(b)) == "ctrl+x m")
        let emptyList = #"{"bindings": []}"#
        let c = try #require(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: emptyList))
        #expect(ClaudeKeybindings.cycleMode(json(c)) == "ctrl+x m")
    }

    @Test func leavesFilesItCantReadAlone() {
        #expect(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: "{ not json") == nil)
        #expect(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: #"{"bindings": {}}"#) == nil)
        #expect(ClaudeKeybindings.adding(modeKey: "ctrl+x m", to: "[]") == nil)
    }
}
