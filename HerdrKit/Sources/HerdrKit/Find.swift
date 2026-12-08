import Foundation
import Synchronization

/// Which of an item's texts Find found the words in. `body` shows as the
/// item shows: a message, a prompt, a step's line, a command's name.
/// `more` shows once opened, or shown in full: thinking, a step's output,
/// a command's output past its first lines, what a notice folds.
public enum FindPart: Sendable, Hashable {
    case body, more
}

/// One place Find found the words: the row, the item in it, which of the
/// item's texts, and which of the words' occurrences in that text.
public struct FindHit: Sendable, Hashable {
    public let row: String
    public let item: String
    public let part: FindPart
    /// Which occurrence in that text, from 0.
    public let ordinal: Int
    /// The text's line it starts on, from 0.
    public let line: Int

    public init(row: String, item: String, part: FindPart, ordinal: Int, line: Int) {
        self.row = row
        self.item = item
        self.part = part
        self.ordinal = ordinal
        self.line = line
    }
}

/// Find in a conversation (⌘F), as a browser finds words on a page: each
/// occurrence counts, in the texts Messages shows, and only there. A word
/// only the transcript holds (a tool's name, a command's description, a
/// link's address, an edit's "file updated") isn't found: it couldn't be
/// shown.
public enum Find {
    /// Case and accents aside.
    public static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// Where `query` is in `text`, in order, each with the line it starts on.
    public static func occurrences(of query: String, in text: String) -> [(range: Range<String.Index>, line: Int)] {
        guard !query.isEmpty else { return [] }
        var found: [(range: Range<String.Index>, line: Int)] = []
        var from = text.startIndex
        var counted = text.startIndex
        var line = 0
        while from < text.endIndex, let range = text.range(of: query, options: options, range: from ..< text.endIndex) {
            // As Messages cuts a text in lines: at each "\n". Its bytes: a
            // walk by characters takes most of the time on long outputs.
            for byte in text.utf8[counted ..< range.lowerBound] where byte == 10 { line += 1 }
            counted = range.lowerBound
            found.append((range, line))
            from = range.upperBound
        }
        return found
    }

    /// Each occurrence of `query` in `rows`, in the order they show: row by
    /// row, item by item, then text by text. `folder` and `home` shorten
    /// the paths of steps' lines, as Messages does.
    public static func hits(_ query: String, in rows: some Sequence<TranscriptRow>, folder: String = "",
                            home: String = NSHomeDirectory()) -> [FindHit] {
        guard !query.isEmpty else { return [] }
        var hits: [FindHit] = []
        for row in rows {
            let items: [TranscriptItem] = switch row {
            case .item(let item): [item]
            case .activity(_, let items): items
            }
            for item in items {
                for (part, text) in item.findTexts(folder: folder, home: home) {
                    for (ordinal, found) in occurrences(of: query, in: text).enumerated() {
                        hits.append(FindHit(row: row.id, item: item.id, part: part, ordinal: ordinal, line: found.line))
                    }
                }
            }
        }
        return hits
    }

    /// Markdown as Messages shows it (`MarkdownView`): block by block, each
    /// block's inline marks read as `AttributedString` reads them (a link
    /// shows its words, not its address; `**`, `` ` `` don't show); a code
    /// block's language over its code; each text drawn apart on its own line.
    public static func shown(markdown: String) -> String {
        if let known = shownCache.withLock({ $0[markdown] }) { return known }
        var texts: [String] = []
        for block in MarkdownBlock.parse(markdown) {
            switch block {
            case .paragraph(let text), .heading(_, let text), .quote(let text):
                texts.append(inline(text))
            case .code(let language, let text):
                if !language.isEmpty { texts.append(language) }
                texts.append(text)
            case .list(let items):
                for item in items {
                    if item.checked == nil { texts.append(item.number.map { "\($0)." } ?? (item.level == 0 ? "•" : "◦")) }
                    texts.append(inline(item.text))
                }
            case .table(let header, _, let rows):
                texts += header.map(inline)
                for row in rows { texts += row.map(inline) }
            case .rule:
                break
            }
        }
        let shown = texts.joined(separator: "\n")
        shownCache.withLock { cache in
            if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
            cache[markdown] = shown
        }
        return shown
    }

    /// Each Markdown text as it shows, read once: Find reads every message at each key.
    private static let shownCache = Mutex<[String: String]>([:])

    /// A block's words without their inline marks, as `MarkdownView` reads them.
    static func inline(_ text: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard let read = try? AttributedString(markdown: text, options: options) else { return text }
        return String(read.characters)
    }

    /// A path as a step's line shows it: under the session's folder, from
    /// there; under the home folder, from `~`. Other words on one line.
    public static func short(_ s: String, folder: String, home: String = NSHomeDirectory()) -> String {
        if !folder.isEmpty, s.hasPrefix(folder + "/") { return String(s.dropFirst(folder.count + 1)) }
        if s.hasPrefix(home + "/") { return "~" + s.dropFirst(home.count) }
        return s.replacingOccurrences(of: "\n", with: " ")
    }
}

extension TranscriptItem {
    /// The texts Find looks in, as Messages shows the item: one at most for
    /// each part, in the order they show.
    public func findTexts(folder: String = "", home: String = NSHomeDirectory()) -> [(part: FindPart, text: String)] {
        let texts: [(part: FindPart, text: String)] = switch kind {
        case .prompt(let text, let images):
            [(.body, Self.bubbleWords(text, images: images))]
        case .command(let name, let output):
            [(.body, name), (.more, output ?? "")]
        case .text(let text):
            [(.body, Find.shown(markdown: text))]
        case .thinking(let text):
            [(.more, text)]
        case .tool(let call):
            call.findTexts(folder: folder, home: home)
        case .notice(let notice):
            notice.findTexts
        }
        return texts.filter { !$0.text.isEmpty }
    }

    /// The words in a prompt's bubble: without picture marks, the `hc send`
    /// wrapping, or the passages it quoted (they show over the bubble).
    public static func bubbleWords(_ text: String, images: Int) -> String {
        let shown = images > 0 ? Transcript.withoutImageTags(text) : text
        let words = Transcript.sentWithHC(shown)?.words ?? shown
        return QuotedPrompt(parsing: words)?.request ?? words
    }
}

extension ToolCall {
    /// A step's texts: what its line names, then the output it shows once
    /// opened. A question shows its questions and answers, and how it
    /// ended, in the words under them; a plan, its words.
    func findTexts(folder: String, home: String) -> [(part: FindPart, text: String)] {
        switch name {
        case "AskUserQuestion":
            let answers = result?.answers ?? []
            var lines: [String] = []
            for question in AskQuestion.list(input) {
                lines.append(question.question)
                if let answer = answers.first(where: { $0.question == question.question }) { lines.append(answer.answer) }
            }
            if let result {
                if let declined = result.declined {
                    lines.append(declined.isEmpty ? "Not answered" : "Not answered: \(declined)")
                } else if answers.isEmpty {
                    lines.append(result.text)
                }
            } else {
                lines.append("Waiting for your answer…")
            }
            return [(.body, lines.joined(separator: "\n"))]
        case "ExitPlanMode":
            return [(.more, Find.shown(markdown: input["plan"]?.string ?? ""))]
        default:
            var texts: [(part: FindPart, text: String)] = [(.body, Find.short(lineWords, folder: folder, home: home))]
            if let output = shownOutput { texts.append((.more, output)) }
            return texts
        }
    }

    /// What a step's line names: a command's first line, else the summary.
    var lineWords: String {
        switch name {
        case "Bash", "PowerShell", "Shell":
            let command = input["command"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let first = command.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
            return first.isEmpty ? summary : first
        default:
            return summary
        }
    }

    /// The output a step shows once opened: a sub-agent's reply, else what
    /// the tool gave back, unless it only says it went in.
    var shownOutput: String? {
        guard let result else { return nil }
        if name == "Agent" || name == "Task" {
            return result.agent?.background == true ? nil : Find.shown(markdown: Self.agentReply(result.text))
        }
        return result.text.isEmpty || saysOnlyDone ? nil : result.text
    }

    /// A sub-agent's answer without the lines Claude Code adds for Claude
    /// (`agentId: … (use SendMessage…)`, `<usage>…</usage>`).
    public static func agentReply(_ text: String) -> String {
        var t = text
        if let r = t.range(of: "\nagentId: ", options: .backwards) { t = String(t[..<r.lowerBound]) }
        if let r = t.range(of: "<usage>", options: .backwards) { t = String(t[..<r.lowerBound]) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A result that only says it went in ("The file … has been updated
    /// successfully.", "Todos have been modified successfully…"): the change
    /// or the list above says more.
    public var saysOnlyDone: Bool {
        guard let result, !result.isError else { return false }
        let t = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return t.hasPrefix("The file ") || t.hasPrefix("File created successfully")
        case "TodoWrite": return t.hasPrefix("Todos have been modified successfully")
        default: return false
        }
    }
}

extension Notice {
    /// A notice's texts: its line, then what it folds.
    var findTexts: [(part: FindPart, text: String)] {
        switch self {
        case .compacted(let summary): [(.more, Find.shown(markdown: summary ?? ""))]
        case .task(_, _, let summary, _, let result, _): [(.body, summary), (.more, Find.shown(markdown: result ?? ""))]
        case .message(_, let text): [(.more, Find.shown(markdown: text))]
        case .error(let text), .info(let text): [(.body, text)]
        case .hookFeedback(let text): [(.more, text)]
        // The condition shows over the reason, and only with it.
        case .goal(let goal): goal.reason.map { [(.more, "Goal: " + goal.condition + "\n" + Find.shown(markdown: $0))] } ?? []
        case .reverted(_, let files): [(.body, files.map(\.path).joined(separator: "\n"))]
        case .interrupted, .turnEnded, .agentsStopped: []
        }
    }
}
