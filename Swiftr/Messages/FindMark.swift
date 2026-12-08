import AppKit
import HerdrKit
import SwiftUI

/// Find's place in a conversation (⌘F): the occurrence shown, and the words.
struct FindSpot: Equatable {
    let hit: FindHit
    /// The words looked for.
    let query: String
    /// Its row shows while its turn is folded (a long message): the turn stays folded.
    let shownFolded: Bool
    /// Each step marks and scrolls again, to the same place too.
    let token = UUID()

    init(hit: FindHit, query: String, shownFolded: Bool) {
        self.hit = hit
        self.query = query
        self.shownFolded = shownFolded
    }
}

extension View {
    /// Find's mark over this text, when Find's place is in it.
    func findMark(_ spot: FindSpot?, _ part: FindPart) -> some View {
        overlay {
            if let spot, spot.hit.part == part {
                FindMark(spot: spot)
            }
        }
    }
}

/// Over the text Find's place is in: marks the words there, and scrolls the
/// conversation to them. Where the texts drawn don't hold them (a step's
/// line, which can't be selected), it marks the whole of what it lies over.
struct FindMark: NSViewRepresentable {
    let spot: FindSpot

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) { view.show(spot) }

    #if DEBUG
    /// What the last mark found, for the debug hooks' dump.
    static var debugLast = "-"
    #endif

    final class Marker: NSView {
        private var spot: FindSpot?
        /// The words' lines, in this view's points; none for the whole view.
        private var lines: [CGRect] = []
        private var marked = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ spot: FindSpot) {
            guard spot != self.spot else { return }
            self.spot = spot
            lines = []
            marked = false
            needsDisplay = true
            Task { [weak self] in await self?.mark(spot) }
        }

        /// Marks the words once their row stopped moving: a turn, a group of
        /// steps or a step that just opened lays its texts out a moment later,
        /// and the list may still hold its end.
        private func mark(_ spot: FindSpot) async {
            var last: CGRect?
            var exactly = false
            for attempt in 0 ..< 16 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(80)) }
                guard self.spot == spot else { return }
                guard window != nil, let list = listView, let document = list.documentView else { continue }
                let found = find(spot)
                // Texts drawn only once on screen come after the list brings their row.
                if found == nil, attempt == 4 { bringIntoView(bounds, of: list) }
                let at = document.convert(bounds, from: self)
                defer { last = at }
                guard let found, found.exact || attempt >= 10, at == last else { continue }
                lines = found.lines
                exactly = found.exact
                break
            }
            guard self.spot == spot, let list = listView else { return }
            marked = true
            needsDisplay = true
            let union = lines.reduce(CGRect.null) { $0.union($1) }
            bringIntoView(union.isNull ? bounds : union, of: list)
            #if DEBUG
            FindMark.debugLast = lines.isEmpty ? "whole \(Int(bounds.width))x\(Int(bounds.height))"
                : "\(exactly ? "exact" : "last drawn") occurrence \(spot.hit.ordinal), \(lines.count) lines (\(Marker.debugLines)) at \(lines.map { "\($0.integral)" }.joined(separator: " "))"
            #endif
        }

        /// The occurrence's lines in this view: the one counted, else the
        /// last one the texts under it show (`exact` false).
        private func find(_ spot: FindSpot) -> (lines: [CGRect], exact: Bool)? {
            guard let document = listView?.documentView else { return nil }
            // The texts under this view, as they read: top to bottom, then left to right.
            // A line of code wider than its box reaches out of it: its middle's height is enough.
            let texts = PassageMark.texts(in: document).compactMap { view -> (view: NSView, frame: CGRect)? in
                let frame = convert(view.bounds, from: view)
                let under = frame.midY >= bounds.minY && frame.midY <= bounds.maxY && frame.maxX > bounds.minX && frame.minX < bounds.maxX
                return under ? (view, frame) : nil
            }.sorted { a, b in
                abs(a.frame.minY - b.frame.minY) > 1 ? a.frame.minY < b.frame.minY : a.frame.minX < b.frame.minX
            }
            var seen = 0
            var latest: (view: NSView, range: NSRange)?
            for (view, _) in texts {
                let count = view.accessibilityNumberOfCharacters()
                guard count > 0,
                      let words = view.accessibilityString(for: NSRange(location: 0, length: count)) ?? view.accessibilityValue() as? String
                else { continue }
                let string = words as NSString
                var from = 0
                while from < string.length {
                    let range = string.range(of: spot.query, options: [.caseInsensitive, .diacriticInsensitive],
                                             range: NSRange(location: from, length: string.length - from))
                    guard range.location != NSNotFound else { break }
                    latest = (view, range)
                    if seen == spot.hit.ordinal { return place(range, in: view).map { ($0, true) } }
                    seen += 1
                    from = NSMaxRange(range)
                }
            }
            return latest.flatMap { place($0.range, in: $0.view) }.map { ($0, false) }
        }

        /// The lines of `range` in `view`, in this view's points; a box that
        /// scrolls sideways (code, a wide table) brings them in first.
        private func place(_ range: NSRange, in view: NSView) -> [CGRect]? {
            let lines = Self.lines(of: range, in: view)
            guard !lines.isEmpty else { return nil }
            if let inner = view.enclosingScrollView, inner !== listView, let box = inner.documentView {
                var shown = box.convert(lines.reduce(CGRect.null) { $0.union($1) }, from: view).insetBy(dx: -24, dy: 0)
                // Words that show with the box at its start: from there, as the box reads at first.
                if shown.maxX <= inner.contentView.bounds.width {
                    shown = CGRect(x: 0, y: shown.minY, width: max(1, shown.maxX), height: shown.height)
                }
                box.scrollToVisible(shown)
            }
            return lines.map { convert($0, from: view) }
        }

        /// The lines of `range` in `view`, in its points, on the lines the
        /// view itself breaks its words on: TextKit, laying the whole text out
        /// again, can keep a word on the line before (as many lines, a word's
        /// place off on the next). Each line's words laid out alone give
        /// where the range starts and ends on it. Else as a quote's mark.
        static func lines(of range: NSRange, in view: NSView) -> [CGRect] {
            let exact = onTheViewsLines(range, in: view)
            #if DEBUG
            debugLines = exact == nil ? "TextKit's lines" : "the view's lines"
            #endif
            return exact ?? SelectionWatch.Watcher.lines(of: range, in: view)
        }

        #if DEBUG
        /// Which lines the last mark took.
        static var debugLines = "-"
        #endif

        private static func onTheViewsLines(_ range: NSRange, in view: NSView) -> [CGRect]? {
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
            return rects.compactMap { rect in
                var line = rect.intersection(CGRect(origin: .zero, size: b.size))
                guard !line.isNull else { return nil }
                // TextKit's points run down from the top, as a flipped view's.
                if !view.isFlipped { line.origin.y = b.height - line.maxY }
                return line.offsetBy(dx: b.minX, dy: b.minY)
            }
        }

        /// The conversation's scroll view: the outermost one around this view.
        private var listView: NSScrollView? {
            var list: NSScrollView?
            var view = superview
            while let v = view {
                if let scroll = v as? NSScrollView { list = scroll }
                view = v.superview
            }
            return list
        }

        /// Scrolls the list so that `rect` (in this view's points) is in the
        /// middle of what shows over the field, unless it shows well already;
        /// what is taller than most of it, from its top.
        private func bringIntoView(_ rect: CGRect, of list: NSScrollView) {
            let clip = list.contentView
            guard clip.isFlipped else { return }
            let target = clip.convert(rect, from: self)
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

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            // Words that wrapped anew: their lines again, where the list is.
            guard marked, !lines.isEmpty, let spot, let found = find(spot) else { return }
            lines = found.lines
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard marked else { return }
            // One path, filled once: where two lines' marks meet, no darker band.
            let path = NSBezierPath()
            if lines.isEmpty {
                path.append(NSBezierPath(roundedRect: bounds.insetBy(dx: -4, dy: -2), xRadius: 6, yRadius: 6))
            } else {
                for line in lines {
                    path.append(NSBezierPath(roundedRect: line.insetBy(dx: -2, dy: -1), xRadius: 3, yRadius: 3))
                }
            }
            NSColor.systemYellow.withAlphaComponent(0.45).setFill()
            path.fill()
        }
    }
}
