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
                if found == nil, attempt == 4 { ConversationScroll.bring(bounds, from: self, in: list) }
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
            ConversationScroll.bring(union.isNull ? bounds : union, from: self, in: list)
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

        /// The lines of `range` in `view`, in its points (see `TextLines`).
        static func lines(of range: NSRange, in view: NSView) -> [CGRect] {
            let exact = TextLines.onTheViewsLines(range, in: view)
            #if DEBUG
            debugLines = exact == nil ? "TextKit's lines" : "the view's lines"
            #endif
            return exact ?? TextLines.relaid(range, in: view)
        }

        #if DEBUG
        /// Which lines the last mark took.
        static var debugLines = "-"
        #endif

        /// The conversation's scroll view.
        private var listView: NSScrollView? { ConversationScroll.list(around: self) }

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
