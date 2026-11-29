import Foundation

/// Claude Code's `keybindings.json`: the key that switches its permission
/// mode, what Shift-Tab does when the file gives it another job, and a key
/// added for the mode.
public enum ClaudeKeybindings {
    /// The action that switches to the next mode.
    public static let cycleAction = "chat:cycleMode"

    /// Keys Swiftr may give the mode, best first: chords of Claude Code's
    /// own ⌃X family that it leaves free.
    public static let modeKeys = ["ctrl+x m", "ctrl+x ctrl+p", "ctrl+x ctrl+o"]

    /// The Chat bindings of every block, the later ones winning.
    static func chat(_ json: JSON?) -> [String: JSON] {
        var chat: [String: JSON] = [:]
        for block in json?["bindings"]?.array ?? [] where block["context"]?.string == "Chat" {
            for (key, action) in block["bindings"]?.object ?? [:] { chat[key] = action }
        }
        return chat
    }

    /// The key that switches the mode in Claude's input: the one the file
    /// binds to `chat:cycleMode`, else Shift-Tab unless the file gives it
    /// another job.
    public static func cycleMode(_ json: JSON?) -> String? {
        let chat = chat(json)
        if let bound = chat.filter({ $0.value.string == cycleAction }).keys.sorted().first { return bound }
        return chat["shift+tab"] == nil ? "shift+tab" : nil
    }

    /// What the file gives Shift-Tab instead of the mode: its action
    /// (`command:effort-cycle`), or "" when it takes the key away. Nil when
    /// Shift-Tab still switches the mode.
    public static func shiftTabJob(_ json: JSON?) -> String? {
        guard let action = chat(json)["shift+tab"] else { return nil }
        if action.string == cycleAction { return nil }
        return action.string ?? ""
    }

    /// The first of `modeKeys` the file leaves free.
    public static func freeModeKey(_ json: JSON?) -> String? {
        let chat = chat(json)
        return modeKeys.first { chat[$0] == nil }
    }

    /// `text` with `key` bound to `chat:cycleMode` in Chat, the rest kept
    /// as it was, byte for byte: a line added to the first Chat block, else
    /// a block of its own at the head of `bindings`. A whole new file when
    /// there is none. Nil when the text isn't a keybindings file this can
    /// change safely.
    public static func adding(modeKey key: String, to text: String?) -> String? {
        let pair = "\(quoted(key)): \(quoted(cycleAction))"
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return """
            {
              "$schema": "https://www.schemastore.org/claude-code-keybindings.json",
              "$docs": "https://code.claude.com/docs/en/keybindings",
              "bindings": [
                {
                  "context": "Chat",
                  "bindings": {
                    \(pair)
                  }
                }
              ]
            }

            """
        }
        guard let before = try? JSON(text: text), before["bindings"]?.array != nil else { return nil }
        let added = intoChatBlock(pair, text) ?? asNewBlock(pair, text)
        guard let added, let after = try? JSON(text: added), keeps(before, in: after, adding: key) else { return nil }
        return added
    }

    /// The pair as the first line of the first Chat block's bindings.
    private static func intoChatBlock(_ pair: String, _ text: String) -> String? {
        guard let open = text.firstMatch(of: /"context"\s*:\s*"Chat"\s*,\s*"bindings"\s*:\s*\{/) else { return nil }
        let rest = text[open.range.upperBound...]
        if let empty = rest.prefixMatch(of: /\s*\}/) {
            return String(text[..<open.range.upperBound]) + " \(pair) }" + String(text[empty.range.upperBound...])
        }
        if let line = rest.prefixMatch(of: /\n([ \t]*)"/) {
            return String(text[..<open.range.upperBound]) + "\n\(line.1)\(pair)," + String(rest)
        }
        return String(text[..<open.range.upperBound]) + "\(pair), " + String(rest)
    }

    /// The pair in a Chat block of its own, first in the `bindings` list.
    private static func asNewBlock(_ pair: String, _ text: String) -> String? {
        guard let open = text.firstMatch(of: /"bindings"\s*:\s*\[/) else { return nil }
        let rest = text[open.range.upperBound...]
        let block = "{ \"context\": \"Chat\", \"bindings\": { \(pair) } }"
        if let empty = rest.prefixMatch(of: /\s*\]/) {
            return String(text[..<open.range.upperBound]) + " \(block) ]" + String(text[empty.range.upperBound...])
        }
        let indent = rest.prefixMatch(of: /\n([ \t]*)\S/).map { String($0.1) }
        return String(text[..<open.range.upperBound]) + (indent.map { "\n\($0)\(block)," } ?? "\(block), ") + String(rest)
    }

    /// Everything the file said, it still says; and `key` now switches the mode.
    private static func keeps(_ before: JSON, in after: JSON, adding key: String) -> Bool {
        guard cycleMode(after) == key, case .object(var top) = after, case .object(let old) = before else { return false }
        func triples(_ json: JSON) -> [String] {
            (json["bindings"]?.array ?? []).flatMap { block in
                (block["bindings"]?.object ?? [:]).map { "\(block["context"]?.string ?? "")|\($0.key)|\($0.value)" }
            }
        }
        var left = triples(after)
        for t in triples(before) {
            guard let i = left.firstIndex(of: t) else { return false }
            left.remove(at: i)
        }
        guard left == ["Chat|\(key)|\(JSON.string(cycleAction))"] else { return false }
        top["bindings"] = old["bindings"]
        return JSON.object(top) == before
    }

    private static func quoted(_ s: String) -> String {
        JSON.string(s).text
    }
}
