import AppKit
import HerdrKit
import SwiftUI

extension EnvironmentValues {
    /// The rows are in the AppKit list, whose selection runs across their
    /// texts (`SelectionView`): a line that opens on a click lets its words
    /// be selected too (`ClickLine`).
    @Entry var selectsAcross = false
}

/// A line that opens or folds what is under it on a click: a step, a group
/// of steps, thinking, a turn's header. Where the selection runs across
/// the rows (`selectsAcross`), its words can be selected as any others: a
/// click on them still opens it, through `TapRegion`, since the selection
/// takes the presses over them; elsewhere on the line, SwiftUI's tap. Else
/// a plain button: SwiftUI makes no selectable text inside a button.
struct ClickLine<Label: View>: View {
    @Environment(\.selectsAcross) private var selectsAcross
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        if selectsAcross {
            label
                .textSelection(.enabled)
                .contentShape(.rect)
                .onTapGesture(perform: action)
                .background(TapRegion(action: action))
                .accessibilityAddTraits(.isButton)
        } else {
            Button(action: action) { label }
                .buttonStyle(.plain)
        }
    }
}

/// Behind a `ClickLine`, for the selection: a click on the line's words,
/// which never reaches SwiftUI, runs the line's action.
struct TapRegion: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Region { Region() }

    func updateNSView(_ view: Region, context: Context) {
        view.action = action
    }

    final class Region: NSView {
        var action: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// The region under `point` of `view`, among those inside `top`.
    @MainActor static func region(at point: NSPoint, of view: NSView, in top: NSView) -> Region? {
        func regions(_ view: NSView) -> [Region] {
            view.subviews.flatMap { sub -> [Region] in
                if sub.isHidden { return [] }
                return (sub as? Region).map { [$0] } ?? regions(sub)
            }
        }
        return regions(top).first { $0.bounds.contains($0.convert(point, from: view)) }
    }
}

/// What a conversation's selection (`SelectionView`) asks of its pane.
struct SelectionHooks {
    /// The button that quotes the words selected ("Ask Claude").
    var offer: QuoteOffer?
    /// The conversation's terminal, for the debug hooks.
    var address = ""
    /// The agent's session shown: another one (`/clear`, `/resume`) lets go of the selection.
    var session: ClaudeSession?
    /// The whole conversation as text, rows not read yet too: ⌘A, then ⌘C.
    var allText: @MainActor () async -> String = { "" }
    /// Whether words are selected: the list keeps its rows drawn meanwhile,
    /// since a row let go would take an end of the selection with it.
    var held: @MainActor (Bool) -> Void = { _ in }
}

/// Words selected in a conversation as a web page selects them: a drag
/// runs on from one text to the next (a paragraph, a list's mark and its
/// item, a table's cells, a message) and scrolls the list when it goes past
/// its top or bottom; a double click takes a word, a triple click a
/// paragraph, ⇧-click takes the selection to there; ⌘A takes the whole
/// conversation, ⌘C copies it as it shows (`SelectionText`), Esc lets go.
/// SwiftUI's own selectable texts each select inside themselves only: a
/// drag stopped at the end of the text it began in.
///
/// Over the rows, as big as they are, in the AppKit list: its document
/// sends here the presses over the rows' texts (`AppKitListDocument.hitTest`,
/// `takes`). The selection is painted over the words, blended so that they
/// show through. Where the words are comes from each text's accessibility
/// (`TextLines.Layout`). A click on a link opens it; the pointer is a hand
/// over one. Left out, against SwiftUI's own selection: Look Up, Translate,
/// Services, dragging the words out, and ⇧ with the arrows.
final class SelectionView: NSView, NSMenuItemValidation {
    var hooks = SelectionHooks() {
        didSet {
            if hooks.session != oldValue.session, hasSelection { clear() }
            #if DEBUG
            if !hooks.address.isEmpty {
                Self.views[hooks.address] = Weak(self)
                if let offer = hooks.offer { QuoteOffer.shownOffers[hooks.address] = offer }
            }
            #endif
        }
    }

    /// A text in the rows and where it is, in this view's points.
    private struct Piece {
        let view: NSView
        let frame: CGRect
    }

    /// A place in the words: before character `offset` of a text.
    private struct End {
        weak var view: NSView?
        var offset: Int
        /// The character under the pointer, which a word or a paragraph grows from.
        var character: Int
        /// Between texts, in none: no word or paragraph grows from it.
        var between = false
    }

    /// What a drag takes: characters, or whole words (a double click) or
    /// paragraphs (a triple click).
    private enum Unit { case character, word, paragraph }

    /// What of a text the selection holds.
    private enum Part { case whole, range(NSRange) }

    private var anchor: End?
    private var focus: End?
    /// The whole conversation (⌘A): every text, those that come later too.
    private var all = false
    private var unit = Unit.character
    /// The word or paragraph the anchor is in.
    private var anchorSpan: NSRange?

    /// The rows' texts in the order they read, read again once they moved.
    private var pieces: [Piece] = []
    private var order: [ObjectIdentifier: Int] = [:]
    private var stale = true

    /// The selection painted, by text: its rects, a plain layer each (a
    /// color, no picture to keep).
    private var marks: [ObjectIdentifier: (layers: [CALayer], rects: [CGRect], dark: Bool)] = [:]
    /// Whether a text's words are dark, on a light background (a bubble, a
    /// light theme), as its accessibility gives their color: read once.
    private var darkWords: [ObjectIdentifier: Bool] = [:]

    /// The press under way: where it began, and whether it moved since.
    private var pressedAt: CGPoint?
    private var moved = false
    /// The press brought the window forward: a link under it doesn't open.
    private var pressActivated = false
    private var activating = false
    /// The pointer's last place in the drag, in the window's points.
    private var dragPoint: NSPoint = .zero
    /// Moves the list while a drag is held past its top or bottom.
    private var scrollTimer: Timer?

    private var tracking: NSTrackingArea?
    private var overLink = false
    private var observers: [NSObjectProtocol] = []
    /// Sees the presses in the window, to let the selection go on one off the words.
    private var presses: Any?
    /// Sees boxes that scroll sideways (code, a wide table) move, while words are selected.
    private var innerScrolls: NSObjectProtocol?
    private var repaintSoon = false
    private var heldNow = false
    /// The words the offer quotes, while it follows the selection.
    private var offerText: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        if let presses { NSEvent.removeMonitor(presses) }
        if let innerScrolls { NotificationCenter.default.removeObserver(innerScrolls) }
        scrollTimer?.invalidate()
    }

    // Asked as often as the document's (`AppKitListDocument.isFlipped`).
    nonisolated override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }
    /// Presses come only as the document sends them.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A drag selects in a window behind others too, as in a browser.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if window?.isKeyWindow != true || !NSApp.isActive { activating = true }
        return true
    }

    /// Whether a press on `hit` comes here: one of the rows' texts.
    func takes(_ hit: NSView) -> Bool {
        guard let superview, hit.isDescendant(of: superview) else { return false }
        return PassageMark.isText(hit)
    }

    // MARK: The window

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if let presses { NSEvent.removeMonitor(presses) }
        presses = nil
        guard let window else { return clear() }
        presses = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.pressed(event) }
            return event
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.restyle() }
            })
        }
        if let clip = enclosingScrollView?.contentView {
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.listScrolled() }
            })
        }
    }

    /// A press in the rows off their words (a gap, a button, a margin):
    /// the selection goes, as a text view's does on a click elsewhere in it.
    /// The press goes on where it was going.
    private func pressed(_ event: NSEvent) {
        guard hasSelection, let window, event.window === window, let document = superview,
              let hit = window.contentView?.superview?.hitTest(event.locationInWindow),
              hit !== self, !takes(hit), hit.isDescendant(of: document), !(hit is NSScroller)
        else { return }
        clear()
    }

    /// Light or dark: the words' colors read again, once the rows took the
    /// new look, and every mark painted afresh.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        restyle()
        DispatchQueue.main.async { [weak self] in
            guard let self, !marks.isEmpty else { return }
            darkWords = [:]
            for mark in marks.values { mark.layers.forEach { $0.removeFromSuperlayer() } }
            marks = [:]
            paint()
        }
    }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.restyle() }
        return true
    }

    /// The keyboard went elsewhere (the field): the selection stays, grayed, and the offer goes.
    override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in
            self?.restyle()
            self?.hooks.offer?.hide()
        }
        return true
    }

    /// The rows changed (rows came, a turn opened, another width, a box
    /// scrolled sideways): the selection's texts may have moved.
    func contentChanged() {
        stale = true
        guard hasSelection, !repaintSoon else { return }
        repaintSoon = true
        // Once laid out.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            repaintSoon = false
            #if DEBUG
            let started = CACurrentMediaTime()
            defer { repaints.append((CACurrentMediaTime() - started) * 1000) }
            #endif
            readPieces()
            // A text the selection ends in is gone from the rows.
            if !all, [anchor?.view, focus?.view].contains(where: { $0.map { order[ObjectIdentifier($0)] == nil } ?? true }) {
                return clear()
            }
            changed()
            if offerText != nil { followOffer() }
        }
    }

    /// The list moved: the offer follows, and a drag held still takes in
    /// what came under the pointer (a mouse's wheel turned meanwhile).
    private func listScrolled() {
        if pressedAt != nil, moved, scrollTimer == nil { extend(to: convert(dragPoint, from: nil)) }
        if offerText != nil { followOffer() }
    }

    // MARK: The texts

    /// The rows' texts, in the order they read; in a box that scrolls
    /// sideways, what shows of them.
    private func readPieces() {
        guard stale else { return }
        stale = false
        guard let document = superview else {
            pieces = []
            order = [:]
            return
        }
        let found = PassageMark.texts(in: document).compactMap { view -> Piece? in
            var frame = convert(view.bounds, from: view)
            if let shown = shownPart(of: view) { frame = frame.intersection(shown) }
            return !frame.isNull && frame.width > 0 && frame.height > 0 ? Piece(view: view, frame: frame) : nil
        }
        pieces = SelectionText.readingOrder(found.map(\.frame)).map { found[$0] }
        order = [:]
        for (i, piece) in pieces.enumerated() { order[ObjectIdentifier(piece.view)] = i }
    }

    /// The place in the words nearest `point`, in this view's points. In a
    /// text, between its characters; beside one, at its line's start or end;
    /// between texts, at the start of the next one down.
    private func end(at point: CGPoint) -> End? {
        readPieces()
        guard let last = pieces.last else { return nil }
        // The texts level with the point: the nearest across.
        var best: (i: Int, dx: CGFloat)?
        for (i, piece) in pieces.enumerated() where point.y >= piece.frame.minY && point.y < piece.frame.maxY {
            let dx = max(piece.frame.minX - point.x, 0, point.x - piece.frame.maxX)
            if best == nil || dx < best!.dx { best = (i, dx) }
        }
        if let best {
            let view = pieces[best.i].view
            guard let layout = TextLines.layout(of: view) else { return End(view: view, offset: 0, character: 0) }
            let local = TextLines.fromView(view.convert(point, from: self), view)
            let offset = layout.offset(at: local)
            let character = layout.character(at: local) ?? max(0, min(offset, layout.text.length) - (local.x > 0 ? 1 : 0))
            return End(view: view, offset: offset, character: character)
        }
        if let next = pieces.first(where: { $0.frame.minY > point.y }) {
            return End(view: next.view, offset: 0, character: 0, between: true)
        }
        let length = last.view.accessibilityNumberOfCharacters()
        return End(view: last.view, offset: length, character: max(0, length - 1), between: true)
    }

    /// The word or paragraph `end` is in, as the selection's unit counts them.
    private func span(of end: End) -> NSRange? {
        guard unit != .character, !end.between, let view = end.view,
              let layout = TextLines.layout(of: view), layout.text.length > 0
        else { return nil }
        if layout.cut { return NSRange(location: 0, length: layout.text.length) }
        let at = min(max(0, end.character), layout.text.length - 1)
        return unit == .word
            ? layout.text.doubleClick(at: at)
            : (layout.text.string as NSString).paragraphRange(for: NSRange(location: at, length: 0))
    }

    /// The selection's ends in reading order: a text's place in `pieces`
    /// and a character in it; words or paragraphs whole when a double or
    /// triple click began it.
    private func ends() -> (start: (i: Int, at: Int), end: (i: Int, at: Int))? {
        guard anchor != nil else { return nil }
        readPieces()
        guard let anchor, let focus, let a = anchor.view, let f = focus.view,
              let ai = order[ObjectIdentifier(a)], let fi = order[ObjectIdentifier(f)]
        else { return nil }
        var from = (i: ai, at: anchor.offset)
        var to = (i: fi, at: focus.offset)
        let forward = (from.i, from.at) <= (to.i, to.at)
        if unit != .character {
            let focusSpan = span(of: focus)
            if forward {
                from.at = anchorSpan?.location ?? from.at
                to.at = focusSpan.map(NSMaxRange) ?? to.at
            } else {
                from.at = anchorSpan.map(NSMaxRange) ?? from.at
                to.at = focusSpan?.location ?? to.at
            }
        }
        return forward ? (from, to) : (to, from)
    }

    /// The texts the selection holds some of, in reading order, and what.
    private func runs() -> [(piece: Piece, part: Part)] {
        guard all || anchor != nil else { return [] }
        readPieces()
        if all { return pieces.map { ($0, .whole) } }
        guard let span = ends(), span.start.i <= span.end.i else { return [] }
        let (start, end) = span
        var out: [(piece: Piece, part: Part)] = []
        for i in start.i ... end.i {
            let piece = pieces[i]
            let from = i == start.i ? start.at : 0
            if i == end.i {
                if end.at > from { out.append((piece, .range(NSRange(location: from, length: end.at - from)))) }
            } else if from == 0 {
                out.append((piece, .whole))
            } else {
                let length = piece.view.accessibilityNumberOfCharacters()
                if length > from { out.append((piece, .range(NSRange(location: from, length: length - from)))) }
            }
        }
        return out
    }

    private var hasSelection: Bool { all || !marks.isEmpty }

    // MARK: Painting

    /// The selection changed: painted again; the list keeps its rows while there is one.
    private func changed() {
        paint()
        let has = hasSelection
        watchInnerScrolls(has)
        guard has != heldNow else { return }
        heldNow = has
        let held = hooks.held
        // Not while SwiftUI updates its views.
        DispatchQueue.main.async { held(has) }
    }

    /// Over the words of each text the selection holds some of, a layer per
    /// line. A text held whole is painted whole, as a text view paints the
    /// lines a selection runs past; it needs no layout. What a box that
    /// scrolls sideways hides is left out.
    private func paint() {
        let runs = runs()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var kept = Set<ObjectIdentifier>()
        var looks: [Bool: (color: CGColor, filter: String)] = [:]
        for (n, run) in runs.enumerated() {
            let view = run.piece.view
            var rects: [CGRect]
            switch run.part {
            case .whole:
                rects = [run.piece.frame]
            case .range(let range):
                if let layout = TextLines.layout(of: view) {
                    rects = TextLines.toView(layout.rects(of: range, continues: n < runs.count - 1), view).map { convert($0, from: view) }
                } else {
                    rects = [run.piece.frame]
                }
            }
            if let shown = shownPart(of: view) {
                rects = rects.map { $0.intersection(shown) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
            }
            guard !rects.isEmpty else { continue }
            let key = ObjectIdentifier(view)
            kept.insert(key)
            if marks[key]?.rects == rects { continue }
            var layers = marks[key]?.layers ?? []
            let dark = marks[key]?.dark ?? wordsAreDark(view)
            while layers.count > rects.count { layers.removeLast().removeFromSuperlayer() }
            while layers.count < rects.count {
                let layer = CALayer()
                let look = looks[dark] ?? style(darkWords: dark)
                looks[dark] = look
                layer.backgroundColor = look.color
                layer.compositingFilter = look.filter
                self.layer?.addSublayer(layer)
                layers.append(layer)
            }
            for (layer, rect) in zip(layers, rects) { layer.frame = rect }
            marks[key] = (layers, rects, dark)
        }
        for (key, mark) in marks where !kept.contains(key) {
            for layer in mark.layers { layer.removeFromSuperlayer() }
            marks[key] = nil
        }
    }

    /// What shows of `view` in the boxes around it that scroll sideways, in
    /// this view's points; nil when it is in none.
    private func shownPart(of view: NSView) -> CGRect? {
        guard let document = superview else { return nil }
        var shown: CGRect?
        var current = view.superview
        while let v = current, v !== document {
            if let clip = v as? NSClipView {
                let rect = convert(clip.bounds, from: clip)
                shown = shown.map { $0.intersection(rect) } ?? rect
            }
            current = v.superview
        }
        return shown
    }

    /// The system's selection color, grayed while the keyboard is elsewhere;
    /// blended into the words rather than over them, so that they keep
    /// their color: dark words (on a light background, as in a bubble)
    /// get the light look's color multiplied in, light ones the dark look's
    /// screened in.
    private func style(darkWords: Bool) -> (color: CGColor, filter: String) {
        let active = window?.isKeyWindow == true && window?.firstResponder === self
        var color = NSColor.selectedTextBackgroundColor.cgColor
        (NSAppearance(named: darkWords ? .aqua : .darkAqua) ?? effectiveAppearance).performAsCurrentDrawingAppearance {
            color = (active ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor).cgColor
        }
        return (color, darkWords ? "multiplyBlendMode" : "screenBlendMode")
    }

    /// Whether `view`'s words are dark: the look's own words (dark in the
    /// light look), unless their color is plainly the other way, as in a
    /// bubble; a link's or a mid tone keeps the look's.
    private func wordsAreDark(_ view: NSView) -> Bool {
        let key = ObjectIdentifier(view)
        if let known = darkWords[key] { return known }
        let darkLook = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var dark = !darkLook
        if view.accessibilityNumberOfCharacters() > 0,
           let color = view.accessibilityAttributedString(for: NSRange(location: 0, length: 1))?
               .attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                if let rgb = color.usingColorSpace(.sRGB) {
                    let lightness = 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
                    if darkLook, lightness < 0.35 { dark = true }
                    if !darkLook, lightness > 0.65 { dark = false }
                }
            }
        }
        darkWords[key] = dark
        return dark
    }

    private func restyle() {
        guard !marks.isEmpty else { return }
        let looks = [true: style(darkWords: true), false: style(darkWords: false)]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for mark in marks.values {
            for layer in mark.layers {
                layer.backgroundColor = looks[mark.dark]?.color
                layer.compositingFilter = looks[mark.dark]?.filter
            }
        }
        CATransaction.commit()
    }

    private func watchInnerScrolls(_ on: Bool) {
        if on, innerScrolls == nil {
            innerScrolls = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: nil, queue: nil) { [weak self] note in
                // Posted on the main thread, as views change there.
                guard let clip = note.object as? NSClipView else { return }
                MainActor.assumeIsolated { self?.innerScrolled(clip) }
            }
        } else if !on, let innerScrolls {
            NotificationCenter.default.removeObserver(innerScrolls)
            self.innerScrolls = nil
        }
    }

    /// A clip view moved: one of a box in the rows, the selection's words moved with it.
    private func innerScrolled(_ clip: NSClipView) {
        guard let document = superview, clip.isDescendant(of: document) else { return }
        contentChanged()
    }

    // MARK: The mouse

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
            return
        }
        window?.makeFirstResponder(self)
        stale = true
        offerText = nil
        hooks.offer?.hide()
        let point = convert(event.locationInWindow, from: nil)
        pressedAt = point
        moved = false
        pressActivated = activating
        activating = false
        dragPoint = event.locationInWindow
        guard let end = end(at: point) else { return }
        if event.modifierFlags.contains(.shift), all || anchor != nil {
            // From the selection's start to here.
            if all, let first = pieces.first {
                all = false
                unit = .character
                anchor = End(view: first.view, offset: 0, character: 0)
                anchorSpan = nil
            }
            focus = end
        } else {
            all = false
            unit = event.clickCount >= 3 ? .paragraph : event.clickCount == 2 ? .word : .character
            anchor = end
            focus = end
            anchorSpan = span(of: end)
        }
        changed()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt else { return }
        dragPoint = event.locationInWindow
        let point = convert(event.locationInWindow, from: nil)
        if !moved, hypot(point.x - pressedAt.x, point.y - pressedAt.y) >= 3 { moved = true }
        extend(to: point)
        if scrollTimer == nil, edgeStep() != 0 { startScrolling() }
    }

    override func mouseUp(with event: NSEvent) {
        stopScrolling()
        guard pressedAt != nil else { return }
        pressedAt = nil
        if !moved, event.clickCount <= 1, !event.modifierFlags.contains(.shift) {
            // A click: nothing selected, a place to ⇧-click from; a link
            // opens, unless the click only brought the window forward.
            focus = anchor
            changed()
            #if DEBUG
            let opens = !pressActivated || Self.testing
            #else
            let opens = !pressActivated
            #endif
            if let url = link(at: event.locationInWindow) {
                if opens { open(url) }
            } else if let document = superview,
                      let line = TapRegion.region(at: convert(event.locationInWindow, from: nil), of: self, in: document) {
                // The words of a line that opens on a click (`ClickLine`).
                line.action?()
            }
            return
        }
        showOffer()
    }

    private func extend(to point: CGPoint) {
        guard anchor != nil, let end = end(at: point) else { return }
        focus = end
        changed()
    }

    /// How far the list moves on each step of a drag held past the top or
    /// the bottom of what shows of it (under the window's bar or Find's, over
    /// the field): further the further past; 0 inside.
    private func edgeStep() -> CGFloat {
        guard let list = enclosingScrollView, let window else { return 0 }
        let clip = list.contentView
        let p = clip.convert(dragPoint, from: nil)
        let bar = clip.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
        let top = max(clip.bounds.minY + list.contentInsets.top, bar) + 6
        let bottom = clip.bounds.maxY - list.contentInsets.bottom - 6
        func speed(_ past: CGFloat) -> CGFloat { 3 + min(past, 150) / 150 * 37 }
        if p.y < top { return -speed(top - p.y) }
        if p.y > bottom { return speed(p.y - bottom) }
        return 0
    }

    private func startScrolling() {
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrollStep() }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollTimer = timer
    }

    private func stopScrolling() {
        scrollTimer?.invalidate()
        scrollTimer = nil
    }

    private func scrollStep() {
        let step = edgeStep()
        guard step != 0, pressedAt != nil, let list = enclosingScrollView else { return stopScrolling() }
        let clip = list.contentView
        let wanted = CGRect(origin: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + step), size: clip.bounds.size)
        let origin = clip.constrainBoundsRect(wanted).origin
        if abs(origin.y - clip.bounds.minY) > 0.1 {
            clip.scroll(to: origin)
            list.reflectScrolledClipView(clip)
        }
        extend(to: convert(dragPoint, from: nil))
    }

    // MARK: Links

    /// The text under a point of the window, as a click there finds it.
    private func text(at windowPoint: NSPoint) -> NSView? {
        // The rows' host itself: the document would answer with this view for a press.
        guard let document = superview, let host = document.subviews.first(where: { $0 !== self }),
              let hit = host.hitTest(document.convert(windowPoint, from: nil)), takes(hit)
        else { return nil }
        return hit
    }

    private func link(at windowPoint: NSPoint) -> URL? {
        guard let view = text(at: windowPoint), let layout = TextLines.layout(of: view), layout.hasLinks else { return nil }
        return layout.link(at: TextLines.fromView(view.convert(windowPoint, from: nil), view))
    }

    /// As SwiftUI's text opened it (`MarkdownView`'s `openURL`).
    private func open(_ url: URL) {
        #if DEBUG
        if Self.testing { return Self.opened.append(url.absoluteString) }
        #endif
        if url.isFileURL { _ = PathLink.open(url) } else { NSWorkspace.shared.open(url) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        hover(event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        guard overLink else { return }
        overLink = false
        NSCursor.arrow.set()
    }

    /// A hand over a link, as a web page shows it.
    private func hover(_ windowPoint: NSPoint) {
        let onLink = link(at: windowPoint) != nil
        if onLink {
            NSCursor.pointingHand.set()
        } else if overLink {
            (text(at: windowPoint) != nil ? NSCursor.iBeam : NSCursor.arrow).set()
        }
        overLink = onLink
        #if DEBUG
        hovered = onLink ? "link" : text(at: windowPoint) != nil ? "text" : "none"
        #endif
    }

    // MARK: Keys and menus

    override func keyDown(with event: NSEvent) {
        // Esc
        if event.keyCode == 53, hasSelection { return clear() }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        if all {
            // The rows not read yet are read first.
            let allText = hooks.allText
            Task { @MainActor [weak self] in
                let text = await allText()
                self?.put(text)
            }
            return
        }
        guard let text = copyText(), !text.isEmpty else { return NSSound.beep() }
        put(text)
    }

    override func selectAll(_ sender: Any?) {
        window?.makeFirstResponder(self)
        all = true
        anchor = nil
        focus = nil
        anchorSpan = nil
        // No offer to quote it all.
        offerText = nil
        hooks.offer?.hide()
        stale = true
        changed()
    }

    @objc private func openLink(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { open(url) }
    }

    @objc private func copyLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        put(url.isFileURL ? url.path(percentEncoded: false) : url.absoluteString)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(copy(_:)) ? hasSelection : true
    }

    /// A right click, or a ⌃-click: outside the selection, the word under
    /// the pointer first, as a text view does.
    override func menu(for event: NSEvent) -> NSMenu? {
        window?.makeFirstResponder(self)
        stale = true
        let point = convert(event.locationInWindow, from: nil)
        if !all, !marks.values.contains(where: { $0.rects.contains { $0.contains(point) } }),
           let end = end(at: point), !end.between {
            unit = .word
            anchor = end
            focus = end
            anchorSpan = span(of: end)
            offerText = nil
            hooks.offer?.hide()
            changed()
        }
        return contextMenu(at: event.locationInWindow)
    }

    private func contextMenu(at windowPoint: NSPoint) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "").target = self
        if let url = link(at: windowPoint) {
            menu.addItem(.separator())
            let open = menu.addItem(withTitle: url.isFileURL ? "Show in Finder" : "Open Link", action: #selector(openLink(_:)), keyEquivalent: "")
            open.target = self
            open.representedObject = url
            let copy = menu.addItem(withTitle: url.isFileURL ? "Copy Path" : "Copy Link", action: #selector(copyLink(_:)), keyEquivalent: "")
            copy.target = self
            copy.representedObject = url
        }
        return menu
    }

    // MARK: Copy and the offer

    /// The words selected, as they show: `SelectionText` joins the texts.
    /// Not the whole conversation's (`copy`).
    private func copyText() -> String? {
        guard !all else { return nil }
        let parts = runs().compactMap { run -> SelectionText.Part? in
            let view = run.piece.view
            let count = view.accessibilityNumberOfCharacters()
            guard count > 0 else { return nil }
            let lines = max(1, view.accessibilityLine(for: count - 1) + 1)
            let lineHeight = Double(run.piece.frame.height) / Double(lines)
            switch run.part {
            case .whole:
                let text = view.accessibilityString(for: NSRange(location: 0, length: count)) ?? ""
                return SelectionText.Part(text: text, frame: run.piece.frame, lineHeight: lineHeight)
            case .range(let range):
                let part = NSIntersectionRange(range, NSRange(location: 0, length: count))
                guard part.length > 0, let text = view.accessibilityString(for: part) else { return nil }
                // Where the part's own lines are.
                let rects = TextLines.layout(of: view).map { TextLines.toView($0.rects(of: part), view).map { convert($0, from: view) } } ?? []
                let frame = rects.reduce(CGRect.null) { $0.union($1) }
                return SelectionText.Part(text: text, frame: frame.isNull ? run.piece.frame : frame, lineHeight: lineHeight)
            }
        }
        guard !parts.isEmpty else { return nil }
        var text = SelectionText.join(parts)
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    private func put(_ text: String) {
        #if DEBUG
        // The person's clipboard is theirs: a test's copy goes to the dump.
        if Self.testing { return Self.copied = text }
        #endif
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The offer to quote the words over them, once a drag or a click ends.
    private func showOffer() {
        guard !all, let offer = hooks.offer, let text = copyText().map(QuotedPrompt.tidy), !text.isEmpty else {
            offerText = nil
            hooks.offer?.hide()
            return
        }
        offerText = text
        offer.clearSelection = { [weak self] in self?.clear() }
        followOffer()
    }

    /// The offer over what shows of the selection, between the window's
    /// bar (or Find's) and the field; none while none of it shows.
    private func followOffer() {
        guard let offer = hooks.offer, let text = offerText else { return }
        guard let window, window.firstResponder === self, let over = offer.layer, over.window === window, over.isFlipped,
              let list = enclosingScrollView, !marks.isEmpty
        else { return offer.hide() }
        let clip = list.contentView
        let bar = clip.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
        let top = max(clip.bounds.minY + list.contentInsets.top, bar)
        let room = CGRect(x: clip.bounds.minX, y: top, width: clip.bounds.width,
                          height: clip.bounds.maxY - list.contentInsets.bottom - top)
        let around = marks.values.flatMap(\.rects).reduce(CGRect.null) { $0.union($1) }
        let shown = clip.convert(around, from: self).intersection(room)
        guard !shown.isNull, shown.height > 0 else { return offer.hide() }
        let barInLayer = max(0, over.convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y)
        let place = QuoteOffer.Shown(text: text, around: over.convert(shown, from: clip), room: over.bounds.size, top: barInLayer)
        if offer.shown != place { offer.shown = place }
    }

    /// Nothing selected; the rows' texts let go.
    func clear() {
        all = false
        anchor = nil
        focus = nil
        anchorSpan = nil
        offerText = nil
        hooks.offer?.hide()
        changed()
        pieces = []
        order = [:]
        darkWords = [:]
        stale = true
    }

    // MARK: Debug hooks

    #if DEBUG
    /// Copies and link clicks go to the dump, not the clipboard or a browser (`selection:test`).
    static var testing = false
    static var copied = ""
    static var opened: [String] = []
    private var hovered = "-"
    /// How long each repaint after a change in the rows took, in ms.
    private var repaints: [Double] = []

    private final class Weak {
        weak var view: SelectionView?
        init(_ view: SelectionView) { self.view = view }
    }

    private static var views: [String: Weak] = [:]

    /// The conversation's selection at `address`, else the one in sight.
    static func debugView(_ address: String?) -> SelectionView? {
        if let address, let view = views[address]?.view, view.window != nil { return view }
        return views.values.compactMap(\.view).first { $0.window != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// `selection:<what>[:<x,y>]`: test | all | copy | clear | menu:x,y | hover:x,y,
    /// points from the window's top left. `keys-all` and `keys-copy` go as
    /// Select All and Copy go, from the window's first responder on.
    func debugRun(_ what: String, _ argument: String) -> String? {
        let xy = argument.split(separator: ",").compactMap { Double($0) }
        let at = window.map { NSPoint(x: xy.first ?? 0, y: $0.frame.height - (xy.count > 1 ? xy[1] : 0)) } ?? .zero
        switch what {
        case "test": Self.testing = true
        case "all": selectAll(nil)
        case "copy": copy(nil)
        case "keys-all", "keys-copy":
            let action = what == "keys-all" ? #selector(NSResponder.selectAll(_:)) : #selector(NSText.copy(_:))
            let first = window?.firstResponder
            let done = first?.tryToPerform(action, with: nil) ?? false
            return "\(what): \(done ? "taken" : "not taken") by \(first.map { String(describing: type(of: $0)) } ?? "-")"
        case "clear": clear()
        case "menu":
            let menu = contextMenu(at: at)
            menu.update()
            return "menu: " + menu.items.map { $0.isSeparatorItem ? "—" : $0.title + ($0.isEnabled ? "" : " (off)") }.joined(separator: ", ")
        case "hover": hover(at)
        default: return "selection: \(what)?"
        }
        return nil
    }

    var debugState: [String: Any] {
        let height = window?.frame.height ?? 0
        // Each line painted, in points from the window's top left.
        let painted = marks.values.flatMap(\.rects).map { convert($0, to: nil) }
            .sorted { ($0.maxY, -$0.minX) > ($1.maxY, -$1.minX) }
            .map { "\(Int($0.minX)),\(Int(height - $0.maxY)) \(Int($0.width))x\(Int($0.height))" }
        let first = marks.values.first?.layers.first
        var state: [String: Any] = [
            "all": all, "unit": "\(unit)", "pieces": pieces.count, "marks": marks.count, "layers": marks.values.map(\.layers.count).reduce(0, +),
            "darkWordMarks": marks.values.filter(\.dark).count,
            "painted": Array(painted.prefix(30)), "text": String((copyText() ?? "").prefix(4000)), "offer": offerText ?? "-",
            "hovered": hovered, "firstResponder": window?.firstResponder === self,
            "filter": first.map { "\($0.compositingFilter ?? "-")" } ?? "-",
            "color": first?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }.map { "\($0)" } ?? "-",
            "held": heldNow,
            "repaints": repaints.suffix(20).map { String(format: "%.2f", $0) },
        ]
        if let anchor, let view = anchor.view { state["anchor"] = "\(order[ObjectIdentifier(view)] ?? -1):\(anchor.offset) \(Self.describe(view))" }
        if let focus, let view = focus.view { state["focus"] = "\(order[ObjectIdentifier(view)] ?? -1):\(focus.offset) \(Self.describe(view))" }
        return state
    }

    private static func describe(_ view: NSView) -> String {
        let count = view.accessibilityNumberOfCharacters()
        guard let layout = TextLines.layout(of: view) else {
            let text = view.accessibilityAttributedString(for: NSRange(location: 0, length: count))
            let lines = count > 0 ? view.accessibilityLine(for: count - 1) + 1 : 0
            let ranges = (0 ..< max(0, lines)).map { "\(view.accessibilityRange(forLine: $0))" }.joined(separator: " ")
            return "no layout: count \(count), text \(text?.length ?? -1), lines \(lines): \(ranges)"
        }
        return "count \(count) cut \(layout.cut) size \(layout.size) lines \(layout.lines.map { "\($0.range)@\(Int($0.rect.minY))+\(Int($0.rect.height))" }.joined(separator: " "))"
    }

    static var debugStates: [String: Any] {
        var out: [String: Any] = views.compactMapValues { $0.view?.debugState }
        out["copied"] = copied
        out["opened"] = opened
        out["testing"] = testing
        return out
    }
    #endif
}
