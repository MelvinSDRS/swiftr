import CoreGraphics
import Foundation

/// The words selected in a conversation, as one text to copy: each text
/// drawn apart (a block, a list's mark, a table's cell, a step's line)
/// joined to the next as a web page's selection joins them.
public enum SelectionText {
    /// A text, or the part of it selected, and where it is drawn.
    public struct Part: Sendable, Equatable {
        public var text: String
        /// In points, y running down.
        public var frame: CGRect
        /// Its first line's height.
        public var lineHeight: Double

        public init(text: String, frame: CGRect, lineHeight: Double) {
            self.text = text
            self.frame = frame
            self.lineHeight = lineHeight
        }
    }

    /// `parts`, in the order they show, as one text. Side by side, two parts
    /// are a list's mark and its words (a space) or two cells (a tab). One
    /// under the other: a line break, as between a list's items or a table's
    /// rows; an empty line where the blocks have room between them, as
    /// paragraphs and messages do.
    public static func join(_ parts: [Part]) -> String {
        // Parts side by side, in lines.
        var lines: [[Part]] = []
        for part in parts {
            if let first = lines.last?.first, sideBySide(first, part) {
                lines[lines.count - 1].append(part)
            } else {
                lines.append([part])
            }
        }
        var out = ""
        for (i, line) in lines.enumerated() {
            if i > 0 {
                let above = lines[i - 1]
                // Rows of cells, a list's items: one under the other.
                let rows = above.count > 1 && line.count > 1
                let gap = line[0].frame.minY - above.map(\.frame.maxY).max()!
                let breaks = rows || gap <= 0.6 * line[0].lineHeight ? "\n" : "\n\n"
                out = trimmedEnd(out) + breaks
            }
            for (j, part) in line.enumerated() {
                if j > 0 { out += part.frame.minX - line[j - 1].frame.maxX > 16 ? "\t" : " " }
                out += part.text
            }
        }
        return out
    }

    /// Whether `b` is on `a`'s line, after it.
    static func sideBySide(_ a: Part, _ b: Part) -> Bool {
        level(a.frame, b.frame) && b.frame.minX >= a.frame.minX
    }

    /// Most of the lower one's height level with the other.
    static func level(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        return shared > 0.5 * min(a.height, b.height)
    }

    /// The order texts read in, given where each is drawn (y running down),
    /// as indices into `frames`: from the top; those side by side (a list's
    /// mark and its item, a table's cells) from the left, even when one
    /// starts a little lower.
    public static func readingOrder(_ frames: [CGRect]) -> [Int] {
        let byTop = frames.indices.sorted { (frames[$0].minY, frames[$0].minX) < (frames[$1].minY, frames[$1].minX) }
        var bands: [[Int]] = []
        for i in byTop {
            if let first = bands.last?.first, level(frames[first], frames[i]) {
                bands[bands.count - 1].append(i)
            } else {
                bands.append([i])
            }
        }
        return bands.flatMap { band in band.sorted { frames[$0].minX < frames[$1].minX } }
    }

    private static func trimmedEnd(_ s: String) -> String {
        var s = s
        while let last = s.last, last == "\n" || last == " " { s.removeLast() }
        return s
    }

    /// A whole conversation as text, for ⌘A then ⌘C: each message and step
    /// line as it shows (as Find counts them), without what shows only once
    /// opened (thinking, a step's output); an empty line between rows.
    public static func conversation(_ rows: some Sequence<TranscriptRow>, folder: String = "",
                                    home: String = NSHomeDirectory()) -> String {
        var blocks: [String] = []
        for row in rows {
            let items: [TranscriptItem] = switch row {
            case .item(let item): [item]
            case .activity(_, let items): items
            }
            let words = items.flatMap { item -> [String] in
                if case .text(let markdown) = item.kind { return [plain(markdown: markdown)] }
                return item.findTexts(folder: folder, home: home).filter { $0.part == .body }.map(\.text)
            }
            let text = words.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(text) }
        }
        return blocks.joined(separator: "\n\n")
    }

    /// An answer's Markdown as its words show: a list's items each on a line
    /// after its mark, a table's cells apart by tabs, an empty line between
    /// blocks; no `**` or `` ` ``, a link's words without its address.
    public static func plain(markdown: String) -> String {
        var blocks: [String] = []
        for block in MarkdownBlock.parse(markdown) {
            switch block {
            case .paragraph(let text), .heading(_, let text), .quote(let text):
                blocks.append(Find.inline(text))
            case .code(_, let text):
                blocks.append(text)
            case .list(let items):
                blocks.append(items.map { item in
                    let mark = item.checked.map { $0 ? "☑" : "☐" } ?? item.number.map { "\($0)." } ?? (item.level == 0 ? "•" : "◦")
                    return String(repeating: "  ", count: item.level) + mark + " " + Find.inline(item.text)
                }.joined(separator: "\n"))
            case .table(let header, _, let rows):
                blocks.append(([header] + rows).map { $0.map(Find.inline).joined(separator: "\t") }.joined(separator: "\n"))
            case .rule:
                break
            }
        }
        return blocks.joined(separator: "\n\n")
    }
}
