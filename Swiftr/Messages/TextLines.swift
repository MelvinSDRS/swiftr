import AppKit
import SwiftUI

/// Where words are in SwiftUI's selectable texts, the views whose class name
/// holds `TextInteractionView`. Their accessibility gives their text, with
/// its fonts and spacing, and where they break their lines; not where the
/// words sit on those lines (`accessibilityFrame(for:)` comes back zero).
@MainActor
enum TextLines {
    /// Each line of `range`'s words in `view`, in its points. On the lines
    /// the view breaks its words on when it says them (`onTheViewsLines`);
    /// else on TextKit's own (`relaid`).
    static func lines(of range: NSRange, in view: NSView) -> [CGRect] {
        onTheViewsLines(range, in: view) ?? relaid(range, in: view)
    }

    /// Around `range`'s words in `view`; all of it when they can't be placed.
    static func place(of range: NSRange, in view: NSView) -> CGRect {
        let around = lines(of: range, in: view).reduce(CGRect.null) { $0.union($1) }
        return around.isNull ? view.bounds : around
    }

    /// The lines of `range` in `view`, in its points, on the lines the
    /// view itself breaks its words on: TextKit, laying the whole text out
    /// again, can keep a word on the line before (as many lines, a word's
    /// place off on the next). Each line's words laid out alone give where
    /// the range starts and ends on it. Nil when the view's lines can't be read.
    static func onTheViewsLines(_ range: NSRange, in view: NSView) -> [CGRect]? {
        let count = view.accessibilityNumberOfCharacters()
        guard count > 0, range.length > 0, NSMaxRange(range) <= count,
              let text = view.accessibilityAttributedString(for: NSRange(location: 0, length: count)), text.length == count
        else { return nil }
        let b = view.bounds
        // The lines' tops and heights: the whole text at the view's width.
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: b.width + 1, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var fragments: [CGRect] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, _, _ in fragments.append(rect) }
        let first = view.accessibilityLine(for: range.location)
        let last = view.accessibilityLine(for: NSMaxRange(range) - 1)
        guard fragments.count == view.accessibilityLine(for: count - 1) + 1, first >= 0, last >= first, last < fragments.count
        else { return nil }
        var rects: [CGRect] = []
        for line in first ... last {
            let words = view.accessibilityRange(forLine: line)
            guard words.location != NSNotFound, words.length > 0, NSMaxRange(words) <= count else { return nil }
            let part = NSIntersectionRange(range, words)
            guard part.length > 0 else { continue }
            // The line alone, unwrapped: where the part starts and ends on it.
            let alone = NSTextStorage(attributedString: text.attributedSubstring(from: words))
            let lineLayout = NSLayoutManager()
            let lineContainer = NSTextContainer(size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
            lineContainer.lineFragmentPadding = 0
            lineLayout.addTextContainer(lineContainer)
            alone.addLayoutManager(lineLayout)
            let glyphs = lineLayout.glyphRange(forCharacterRange: NSRange(location: part.location - words.location, length: part.length),
                                               actualCharacterRange: nil)
            let x = lineLayout.boundingRect(forGlyphRange: glyphs, in: lineContainer)
            var row = fragments[line]
            // A line that isn't the last ends with the spacing under it: not the words'.
            let spacing = (storage.attribute(.paragraphStyle, at: part.location, effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
            if line < fragments.count - 1, row.height > spacing { row.size.height -= spacing }
            rects.append(CGRect(x: row.minX + x.minX, y: row.minY, width: x.width, height: row.height))
        }
        guard !rects.isEmpty else { return nil }
        return rects.compactMap { inView($0, view) }
    }

    /// The view's text laid out again by TextKit at its width: each line of
    /// `range`'s glyphs. When that layout breaks lines elsewhere than the
    /// view, their lines all its width, as one.
    static func relaid(_ range: NSRange, in view: NSView) -> [CGRect] {
        let b = view.bounds
        let laid = laidOut(range, in: view) ?? {
            let count = view.accessibilityNumberOfCharacters()
            let rows = max(1, view.accessibilityLine(for: max(0, count - 1)) + 1)
            let height = b.height / CGFloat(rows)
            let first = max(0, view.accessibilityLine(for: range.location))
            let last = max(first, view.accessibilityLine(for: max(range.location, NSMaxRange(range) - 1)))
            return [CGRect(x: 0, y: CGFloat(first) * height, width: b.width, height: CGFloat(last - first + 1) * height)]
        }()
        return laid.compactMap { inView($0, view) }
    }

    /// The view's text with the fonts and spacing its accessibility gives,
    /// laid out by TextKit at its width: each line of `range`'s glyphs,
    /// from the top left; nil when that layout breaks lines elsewhere
    /// than the view.
    private static func laidOut(_ range: NSRange, in view: NSView) -> [CGRect]? {
        let count = view.accessibilityNumberOfCharacters()
        guard count > 0, NSMaxRange(range) <= count,
              let text = view.accessibilityAttributedString(for: NSRange(location: 0, length: count)), text.length == count
        else { return nil }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        // A hair wider: rounding must not push a last word to the next line.
        let container = NSTextContainer(size: CGSize(width: view.bounds.width + 1, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var fragments = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in fragments += 1 }
        guard fragments == view.accessibilityLine(for: count - 1) + 1 else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let bottom = layout.usedRect(for: container).maxY
        let spacing = (storage.attribute(.paragraphStyle, at: max(range.location, NSMaxRange(range) - 1), effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing ?? 0
        var lines: [CGRect] = []
        layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs, in: container) { rect, _ in
            var line = rect
            // A line that isn't the last ends with the spacing under it: not the words'.
            if line.maxY < bottom - 0.5, line.height > spacing { line.size.height -= spacing }
            lines.append(line)
        }
        return lines.isEmpty ? nil : lines
    }

    /// A text as its view lays it out (`TextLines.Layout`), kept while the
    /// view keeps its size and its count of characters.
    static func layout(of view: NSView) -> Layout? {
        let count = view.accessibilityNumberOfCharacters()
        guard count > 0 else { return nil }
        let key = ObjectIdentifier(view)
        let size = view.bounds.size
        if let kept = laidOut[key], kept.view === view, kept.count == count, kept.size == size { return kept.layout }
        guard let layout = Layout(view) else { return nil }
        if laidOut.count > 600 { laidOut = laidOut.filter { $0.value.view != nil } }
        laidOut[key] = Kept(view: view, count: count, size: size, layout: layout)
        return layout
    }

    private final class Kept {
        weak var view: NSView?
        let count: Int
        let size: CGSize
        let layout: Layout

        init(view: NSView, count: Int, size: CGSize, layout: Layout) {
            self.view = view
            self.count = count
            self.size = size
            self.layout = layout
        }
    }

    private static var laidOut: [ObjectIdentifier: Kept] = [:]

    /// A selectable text's words, where its view breaks its lines and how
    /// far each runs, read once (`layout(of:)`). Points run from the view's
    /// top left. On the lines the view says it breaks them on; each line
    /// laid out alone gives where its words sit on it (see `onTheViewsLines`).
    @MainActor final class Layout {
        /// The words, with the fonts and spacing the view draws them in.
        let text: NSAttributedString
        /// Each line's words, and its place: as tall as the line with the
        /// spacing under it, so that lines selected one after the other meet.
        let lines: [(range: NSRange, rect: CGRect)]
        /// The view shows fewer words than it holds (a line cut short by
        /// "…"): where a word sits can't be told, so it goes in a selection whole.
        let cut: Bool
        /// The view's size: a cut text's place.
        let size: CGSize
        let hasLinks: Bool
        /// Each line laid out alone, made when asked. With its text: a layout
        /// manager doesn't keep its text storage, which keeps it.
        private var alone: [Int: (storage: NSTextStorage, layout: NSLayoutManager, container: NSTextContainer, width: CGFloat)] = [:]

        init?(_ view: NSView) {
            let count = view.accessibilityNumberOfCharacters()
            guard count > 0, let text = view.accessibilityAttributedString(for: NSRange(location: 0, length: count)),
                  text.length == count
            else { return nil }
            let lineCount = view.accessibilityLine(for: count - 1) + 1
            guard lineCount > 0 else { return nil }
            var ranges: [NSRange] = []
            for line in 0 ..< lineCount {
                let words = view.accessibilityRange(forLine: line)
                guard words.location != NSNotFound, NSMaxRange(words) <= count else { return nil }
                ranges.append(words)
            }
            self.text = text
            size = view.bounds.size
            var links = false
            text.enumerateAttribute(.link, in: NSRange(location: 0, length: count)) { value, _, stop in
                if value != nil { links = true; stop.pointee = true }
            }
            hasLinks = links
            // The lines' tops and heights: the whole text laid out at the
            // view's width, when it breaks as many lines; else even shares.
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: size.width + 1, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            var fragments: [CGRect] = []
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, _, _ in fragments.append(rect) }
            if fragments.count == lineCount {
                lines = zip(ranges, fragments).map { ($0, CGRect(x: $1.minX, y: $1.minY, width: 0, height: $1.height)) }
            } else {
                let height = size.height / CGFloat(lineCount)
                lines = ranges.enumerated().map { ($1, CGRect(x: 0, y: CGFloat($0) * height, width: 0, height: height)) }
            }
            // Cut: the lines hold fewer words than the text, or a line runs
            // wider than the view.
            let shown = ranges.reduce(0) { $0 + $1.length }
            cut = shown < count - 1 || (lineCount == 1 && Self.naturalWidth(text) > size.width + 2)
        }

        private static func naturalWidth(_ text: NSAttributedString) -> CGFloat {
            text.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin]).width
        }

        /// Line `i` laid out alone.
        private func line(_ i: Int) -> (storage: NSTextStorage, layout: NSLayoutManager, container: NSTextContainer, width: CGFloat) {
            if let kept = alone[i] { return kept }
            let storage = NSTextStorage(attributedString: text.attributedSubstring(from: lines[i].range))
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            // Without the space or line break that ends it.
            let words = (storage.string as NSString)
            var end = words.length
            while end > 0, let scalar = Unicode.Scalar(words.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(scalar) { end -= 1 }
            let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: end), actualCharacterRange: nil)
            let width = end == 0 ? 0 : layout.boundingRect(forGlyphRange: glyphs, in: container).maxX
            let made = (storage, layout, container, width)
            alone[i] = made
            return made
        }

        /// Where the caret before character `offset` of line `i` sits, from the line's start.
        private func x(_ offset: Int, onLine i: Int) -> CGFloat {
            let words = lines[i].range
            let made = line(i)
            let inLine = offset - words.location
            guard inLine > 0 else { return 0 }
            guard inLine < words.length else { return made.width }
            let glyph = made.layout.glyphIndexForCharacter(at: inLine)
            return min(made.layout.location(forGlyphAt: glyph).x + made.layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minX, made.width)
        }

        /// The line at `y`, the nearest one above or below the text.
        private func lineIndex(at y: CGFloat) -> Int {
            lines.firstIndex { y < $0.rect.maxY } ?? lines.count - 1
        }

        /// The caret's place nearest `point` (from the view's top left):
        /// before the character whose first half holds it.
        func offset(at point: CGPoint) -> Int {
            if cut { return point.x < size.width / 2 ? 0 : text.length }
            let i = lineIndex(at: point.y)
            let words = lines[i].range
            // A line's end is before the space or line break that ends it.
            var end = NSMaxRange(words)
            let all = text.string as NSString
            while end > words.location, let scalar = Unicode.Scalar(all.character(at: end - 1)),
                  CharacterSet.newlines.contains(scalar) { end -= 1 }
            let made = line(i)
            let x = point.x - lines[i].rect.minX
            if x <= 0 { return words.location }
            if x >= made.width { return i == lines.count - 1 ? text.length : end }
            var fraction: CGFloat = 0
            let at = made.layout.characterIndex(for: CGPoint(x: x, y: 1), in: made.container,
                                                fractionOfDistanceBetweenInsertionPoints: &fraction)
            return min(end, words.location + at + (fraction > 0.5 ? 1 : 0))
        }

        /// The character drawn under `point`, if any (a link's click).
        func character(at point: CGPoint) -> Int? {
            guard !cut else { return nil }
            let i = lineIndex(at: point.y)
            guard point.y >= lines[i].rect.minY, point.y < lines[i].rect.maxY else { return nil }
            let made = line(i)
            let x = point.x - lines[i].rect.minX
            guard x >= 0, x < made.width else { return nil }
            var fraction: CGFloat = 0
            let at = made.layout.characterIndex(for: CGPoint(x: x, y: 1), in: made.container,
                                                fractionOfDistanceBetweenInsertionPoints: &fraction)
            return lines[i].range.location + at
        }

        /// The link drawn under `point`, if any.
        func link(at point: CGPoint) -> URL? {
            guard hasLinks, let at = character(at: point), at < text.length else { return nil }
            switch text.attribute(.link, at: at, effectiveRange: nil) {
            case let url as URL: return url
            case let string as String: return URL(string: string)
            default: return nil
            }
        }

        /// The places of `range`'s words, a rect per line, from the view's top
        /// left. A line the selection runs past goes on to the view's right
        /// edge, as a text view shows it: its last one too when the
        /// selection `continues` in the next text.
        func rects(of range: NSRange, continues: Bool = false) -> [CGRect] {
            guard range.length > 0 else { return [] }
            if cut { return [CGRect(origin: .zero, size: size)] }
            var rects: [CGRect] = []
            for (i, line) in lines.enumerated() {
                let part = NSIntersectionRange(range, line.range)
                guard part.length > 0 else { continue }
                let x0 = x(part.location, onLine: i)
                var x1 = max(x0, x(NSMaxRange(part), onLine: i))
                if NSMaxRange(range) >= NSMaxRange(line.range), i < lines.count - 1 || continues {
                    x1 = max(x1, size.width - line.rect.minX)
                }
                guard x1 > x0 else { continue }
                rects.append(CGRect(x: line.rect.minX + x0, y: line.rect.minY, width: x1 - x0, height: line.rect.height))
            }
            return rects
        }
    }

    /// Top-left rects of `view`'s text in its own points.
    static func toView(_ rects: [CGRect], _ view: NSView) -> [CGRect] {
        rects.compactMap { inView($0, view) }
    }

    /// A point of the view in points from its text's top left.
    static func fromView(_ point: CGPoint, _ view: NSView) -> CGPoint {
        let b = view.bounds
        return CGPoint(x: point.x - b.minX, y: view.isFlipped ? point.y - b.minY : b.maxY - point.y)
    }

    /// A rect from the top left of the view's text, in the view's points.
    private static func inView(_ rect: CGRect, _ view: NSView) -> CGRect? {
        let b = view.bounds
        var line = rect.intersection(CGRect(origin: .zero, size: b.size))
        guard !line.isNull else { return nil }
        // TextKit's points run down from the top, as a flipped view's.
        if !view.isFlipped { line.origin.y = b.height - line.maxY }
        return line.offsetBy(dx: b.minX, dy: b.minY)
    }
}

/// The conversation's scroll view, around a view in its rows, and what
/// brings a part of the rows into view. Both lists scroll this way: SwiftUI's,
/// and the AppKit one, which doesn't scroll to a row by its id.
@MainActor
enum ConversationScroll {
    /// The outermost scroll view around `view`: a code box's or a table's
    /// own, inside the rows, is not the conversation's.
    static func list(around view: NSView) -> NSScrollView? {
        var list: NSScrollView?
        var current = view.superview
        while let v = current {
            if let scroll = v as? NSScrollView { list = scroll }
            current = v.superview
        }
        return list
    }

    /// Scrolls `list` so that `rect` (in `view`'s points) is in the middle
    /// of what shows between its insets (the field under it, Find's bar
    /// over it), unless it shows well already; what is taller than most of
    /// that room, from its top.
    static func bring(_ rect: CGRect, from view: NSView, in list: NSScrollView) {
        let clip = list.contentView
        guard clip.isFlipped else { return }
        let target = clip.convert(rect, from: view)
        let shown = clip.bounds
        let top = shown.minY + list.contentInsets.top
        let height = shown.height - list.contentInsets.top - list.contentInsets.bottom
        guard height > 0 else { return }
        let margin = height * 0.15
        if target.minY >= top + margin, target.maxY <= top + height - margin { return }
        let y = target.height > height * 0.7
            ? target.minY - list.contentInsets.top - margin
            : target.midY - list.contentInsets.top - height / 2
        let origin = clip.constrainBoundsRect(CGRect(x: shown.minX, y: y, width: shown.width, height: shown.height)).origin
        guard abs(origin.y - shown.minY) > 0.5 else { return }
        clip.scroll(to: origin)
        list.reflectScrolledClipView(clip)
    }
}

/// Behind a row brought into view from elsewhere (a call a notice names):
/// once its place in the rows stops moving (older rows drawn in front, a
/// turn opened), brings it into view. Only where nothing else does: in
/// SwiftUI's list, the pane scrolls to the row by its id.
struct RowReveal: NSViewRepresentable {
    func makeNSView(context: Context) -> Revealer { Revealer() }

    func updateNSView(_ view: Revealer, context: Context) {}

    final class Revealer: NSView {
        private var started = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !started else { return }
            started = true
            Task { [weak self] in await self?.reveal() }
        }

        private func reveal() async {
            var last: CGRect?
            for attempt in 0 ..< 12 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(80)) }
                guard window != nil, let list = ConversationScroll.list(around: self), let document = list.documentView else { continue }
                let at = document.convert(bounds, from: self)
                defer { last = at }
                guard at == last || attempt == 11 else { continue }
                ConversationScroll.bring(bounds, from: self, in: list)
                return
            }
        }
    }
}
