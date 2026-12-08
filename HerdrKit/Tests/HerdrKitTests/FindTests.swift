import Foundation
@testable import HerdrKit
import Testing

struct FindTests {
    private func item(_ id: String, _ kind: TranscriptItem.Kind) -> TranscriptItem {
        TranscriptItem(id: id, kind: kind)
    }

    private func tool(_ id: String, _ name: String, _ input: [String: JSON], result: String? = nil, error: Bool = false) -> TranscriptItem {
        item(id, .tool(ToolCall(id: id, name: name, input: .object(input), result: result.map { ToolResult(text: $0, isError: error) })))
    }

    @Test func occurrencesAsABrowserFindsThem() {
        let text = "Élan, élan\nand ELAN again\n\nelan"
        let found = Find.occurrences(of: "elan", in: text)
        // Case and accents aside, each with its line.
        #expect(found.map(\.line) == [0, 0, 1, 3])
        #expect(found.map { String(text[$0.range]) } == ["Élan", "élan", "ELAN", "elan"])
        // One after the other, never overlapping.
        #expect(Find.occurrences(of: "aa", in: "aaaa").count == 2)
        #expect(Find.occurrences(of: "", in: "text").isEmpty)
    }

    @Test func hitsCountEachOccurrenceWhereItShows() {
        let rows: [TranscriptRow] = [
            .item(item("p", .prompt("Build the badge, then test the badge", images: 0))),
            .activity(id: "a", items: [
                // The line shows the command, not its description; the
                // output shows once the step opens.
                tool("b", "Bash", ["command": .string("swift test\n--filter badge"), "description": .string("Run the badge tests")],
                     result: "ok\nbadge: 3 tests passed"),
                // An edit's result only says it went in: nothing shows it.
                tool("e", "Edit", ["file_path": .string("/repo/Badge.swift")], result: "The file /repo/Badge.swift has been updated successfully."),
            ]),
            .item(item("t", .text("The **badge** works: see [the badge docs](https://example.com/badge)."))),
        ]
        let hits = Find.hits("badge", in: rows, folder: "/repo")
        #expect(hits == [
            FindHit(row: "p", item: "p", part: .body, ordinal: 0, line: 0),
            FindHit(row: "p", item: "p", part: .body, ordinal: 1, line: 0),
            FindHit(row: "a", item: "b", part: .more, ordinal: 0, line: 1),
            FindHit(row: "a", item: "e", part: .body, ordinal: 0, line: 0),
            FindHit(row: "t", item: "t", part: .body, ordinal: 0, line: 0),
            FindHit(row: "t", item: "t", part: .body, ordinal: 1, line: 0),
        ])
        // The line shows a command's first line, its output once opened.
        let single = [TranscriptRow.activity(id: "s", items: [tool("c", "Bash", ["command": .string("swift test --filter Menu")], result: "Test run with 12 tests passed")])]
        #expect(Find.hits("--FILTER", in: single).map(\.part) == [.body])
        #expect(Find.hits("12 tests", in: single).map(\.part) == [.more])
        // Its other lines and its description don't show on the line.
        #expect(Find.hits("filter", in: rows).isEmpty)
        #expect(Find.hits("Run the", in: rows).isEmpty)
        // Nor does a tool's name, or a link's address.
        #expect(Find.hits("Bash", in: rows).isEmpty)
        #expect(Find.hits("example.com", in: rows).isEmpty)
    }

    @Test func markdownReadsAsItShows() {
        // Words across inline marks, as they read.
        let answer = [TranscriptRow.item(item("t", .text("The **badge** `counts` agents, see [the docs](https://example.com).")))]
        #expect(Find.hits("badge counts agents", in: answer).count == 1)
        #expect(Find.hits("the docs.", in: answer).count == 1)
        // A code block's language shows over its code; a table's cells and a
        // list's numbers each on their own.
        let blocks = "```swift\nlet swift = 1\n```\n\n| Name | Kind |\n| --- | --- |\n| swift | language |\n\n1. first *step*\n2. second"
        #expect(Find.shown(markdown: blocks) == "swift\nlet swift = 1\nName\nKind\nswift\nlanguage\n1.\nfirst step\n2.\nsecond")
        #expect(Find.hits("swift", in: [TranscriptRow.item(item("b", .text(blocks)))]).count == 3)
        #expect(Find.hits("Kind swift", in: [TranscriptRow.item(item("b", .text(blocks)))]).isEmpty)
    }

    @Test func linesShowPathsShort() {
        let rows: [TranscriptRow] = [.item(item("r", .tool(ToolCall(id: "r", name: "Read", input: .object(["file_path": .string("/Users/me/repo/Sources/App.swift")])))))]
        #expect(Find.hits("repo", in: rows, folder: "/Users/me/repo", home: "/Users/me").isEmpty)
        #expect(Find.hits("Sources", in: rows, folder: "/Users/me/repo", home: "/Users/me").count == 1)
        // Elsewhere under the home folder: from `~`.
        #expect(Find.hits("repo", in: rows, folder: "/Users/me/other", home: "/Users/me").count == 1)
        #expect(Find.hits("Users", in: rows, folder: "/Users/me/other", home: "/Users/me").isEmpty)
    }

    @Test func promptsShowOnlyTheirBubble() {
        #expect(TranscriptItem.bubbleWords("[Image #1] What colors?", images: 1) == "What colors?")
        #expect(TranscriptItem.bubbleWords(#"<hc from="mac/ppid:12">Reply with one word</hc>"#, images: 0) == "Reply with one word")
        let quoted = QuotedPrompt(quotes: ["the badge counts agents"], request: "Why agents?").text
        #expect(TranscriptItem.bubbleWords(quoted, images: 0) == "Why agents?")
    }

    @Test func questionsShowHowTheyEnded() {
        let input: [String: JSON] = ["questions": .array([.object(["question": .string("Which badge?")])])]
        // Not answered: the words under the question say so.
        var call = ToolCall(id: "q", name: "AskUserQuestion", input: .object(input), result: ToolResult(text: ""))
        call.result?.declined = ""
        #expect(call.findTexts(folder: "", home: "/h").map(\.text) == ["Which badge?\nNot answered"])
        call.result = nil
        #expect(call.findTexts(folder: "", home: "/h").map(\.text) == ["Which badge?\nWaiting for your answer…"])
    }

    @Test func agentsShowTheirReply() {
        var call = ToolCall(id: "g", name: "Agent", input: .object(["description": .string("Look around")]),
                            result: ToolResult(text: "Found the badge code.\nagentId: a1 (use SendMessage to continue)\n<usage>badge</usage>"))
        #expect(call.findTexts(folder: "", home: "/h").map(\.text) == ["Look around", "Found the badge code."])
        // One in the background answers in its notice.
        call.result?.agent = AgentRun(background: true)
        #expect(call.findTexts(folder: "", home: "/h").map(\.text) == ["Look around"])
    }

    @Test func noticesShowTheirLineThenWhatTheyFold() {
        let task = item("k", .notice(.task(id: "1", status: "completed", summary: "Badge tests", result: "All badge tests pass")))
        #expect(task.findTexts().map(\.part) == [.body, .more])
        #expect(item("i", .notice(.interrupted)).findTexts().isEmpty)
        // An empty output adds nothing to look in.
        #expect(item("c", .command("/context", output: nil)).findTexts().map(\.part) == [.body])
    }
}
