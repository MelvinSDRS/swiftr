import CoreGraphics
import Foundation
@testable import HerdrKit
import Testing

struct SelectionTextTests {
    private func part(_ text: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double = 17) -> SelectionText.Part {
        SelectionText.Part(text: text, frame: CGRect(x: x, y: y, width: w, height: h), lineHeight: 17)
    }

    @Test func blocksListsAndCells() {
        // As Messages draws an answer (frames from a real one): a heading, a
        // numbered list (marks and words apart), a paragraph, a table.
        let parts = [
            part("Selection probe", 443, 2557, 117, 19),
            part("1.", 444, 2587, 12),
            part("First numbered item that wraps", 462, 2587, 748, 38),
            part("2.", 444, 2630, 12, 16),
            part("Second numbered item.", 462, 2630, 145, 16),
            part("Then a paragraph.", 443, 2672, 322),
            part("Name", 443, 2703, 34, 15),
            part("What it counts", 534, 2703, 86, 15),
            part("okapi", 443, 2732, 31, 16),
            part("agents done", 534, 2732, 70, 16),
        ]
        #expect(SelectionText.join(parts) == """
        Selection probe

        1. First numbered item that wraps
        2. Second numbered item.

        Then a paragraph.

        Name\tWhat it counts
        okapi\tagents done
        """)
    }

    @Test func linesCloseTogetherAndMessages() {
        // A code box's language over its code: a line break. A message
        // under an answer: an empty line.
        let parts = [
            part("swift", 456, 465, 25, 13),
            part("let zebrafish = 3", 456, 486, 1019),
            part("Look at the badge, please", 942, 594, 254),
        ]
        #expect(SelectionText.join(parts) == "swift\nlet zebrafish = 3\n\nLook at the badge, please")
        // One part, as it is.
        #expect(SelectionText.join([part("just this", 0, 0, 50)]) == "just this")
        #expect(SelectionText.join([]) == "")
    }

    @Test func breaksDontPileUp() {
        // A part that ends its own line doesn't add an empty line more.
        let parts = [part("a paragraph\n", 0, 0, 100), part("next", 0, 40, 100)]
        #expect(SelectionText.join(parts) == "a paragraph\n\nnext")
    }

    @Test func readingOrder() {
        let frames = [
            CGRect(x: 443, y: 2672, width: 322, height: 17),  // 0: a paragraph under the list
            CGRect(x: 462, y: 2587, width: 748, height: 38),  // 1: an item's words, two lines
            CGRect(x: 444, y: 2590, width: 12, height: 17),   // 2: its mark, a little lower
            CGRect(x: 534, y: 2703, width: 86, height: 15),   // 3: a table's second cell
            CGRect(x: 443, y: 2703, width: 34, height: 15),   // 4: its first cell
            CGRect(x: 443, y: 2557, width: 117, height: 19),  // 5: a heading
            CGRect(x: 444, y: 2630, width: 12, height: 16),   // 6: the next mark
            CGRect(x: 462, y: 2630, width: 145, height: 16),  // 7: its words
        ]
        #expect(SelectionText.readingOrder(frames) == [5, 2, 1, 6, 7, 0, 4, 3])
        #expect(SelectionText.readingOrder([]) == [])
    }

    @Test func wholeConversationAsItShows() {
        let rows: [TranscriptRow] = [
            .item(TranscriptItem(id: "p", kind: .prompt("Build the badge", images: 0))),
            .activity(id: "a", items: [
                TranscriptItem(id: "th", kind: .thinking("hidden until opened")),
                TranscriptItem(id: "b", kind: .tool(ToolCall(id: "b", name: "Bash", input: .object(["command": .string("swift build")]),
                                                             result: ToolResult(text: "Build complete!", isError: false)))),
            ]),
            .item(TranscriptItem(id: "t", kind: .text("The **badge** works.\n\n- one\n- two"))),
        ]
        #expect(SelectionText.conversation(rows, folder: "/repo") == """
        Build the badge

        swift build

        The badge works.

        • one
        • two
        """)
    }

    @Test func markdownAsItShows() {
        let markdown = """
        ## Steps

        1. First, with [a link](https://example.com)
        2. Second
           - nested `code`

        | Name | Count |
        | --- | --- |
        | **okapi** | 2 |

        ```swift
        let a = 1
        ```
        """
        #expect(SelectionText.plain(markdown: markdown) == """
        Steps

        1. First, with a link
        2. Second
          ◦ nested code

        Name\tCount
        okapi\t2

        let a = 1
        """)
    }
}
