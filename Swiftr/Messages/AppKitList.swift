import AppKit
import SwiftUI

/// On unless set off (`defaults write com.melvinsiadous.Swiftr
/// messagesAppKitList -bool false`; `defaults delete` the same key to come
/// back): a conversation's rows, still drawn by SwiftUI, in an AppKit
/// scroll view rather than SwiftUI's. A frame of a scroll costs the main
/// thread less there: no drag regions of the whole window worked out
/// again, no SwiftUI hit test for each wheel event (2026-11-17, a made-up
/// trackpad swipe: ~3.5 ms a frame rather than ~8.5; a very long
/// conversation kept 60 frames a second where SwiftUI's showed ~19).
/// While the rows move, AppKit no longer tells each view under them where
/// it is on every frame, and the rows take no safe area (2026-11-18, made-up
/// swipes: ~1 ms a frame rather than ~4 with the steps folded, and rather
/// than ~8 with every step open; see `AppKitListClip` and `AppKitListHooks`).
/// It scrolls to no row by its id: what shows a row (Find, a revealed call,
/// a quoted passage) scrolls the list itself, from its mark
/// (`ConversationScroll`).
struct AppKitList<Content: View, Geometry: Equatable>: NSViewRepresentable {
    let content: Content
    /// The list's height above what floats at the bottom (the field,
    /// Claude's question): the rows run under that, and the last one ends
    /// above it.
    let roomAbove: CGFloat
    /// The height of what floats over the rows' top (Find's bar): the
    /// first row can scroll out from under it.
    var topCover: CGFloat = 0
    /// Words selected across the rows' texts (`SelectionView`).
    var selection = SelectionHooks()
    /// SwiftUI's scroll position, which the list's own code sets to the
    /// end: the jump button, rows that come while at the end.
    @Binding var position: ScrollPosition
    /// As `onScrollGeometryChange(for:of:action:)`.
    let geometry: (ScrollGeometry) -> Geometry
    let changed: (Geometry, Geometry) -> Void

    @MainActor final class Coordinator {
        weak var view: AppKitListView?
        var last: Geometry?
        var position: ScrollPosition?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AppKitListView {
        let view = AppKitListView(root: root(context))
        context.coordinator.view = view
        return view
    }

    func updateNSView(_ view: AppKitListView, context: Context) {
        let coordinator = context.coordinator
        let binding = $position
        view.moved = { [geometry, changed] scroll in
            let new = geometry(scroll)
            defer { coordinator.last = new }
            // The first counts too: a list too short to scroll may report
            // nothing else, and only this one tells the pane its top shows.
            if let old = coordinator.last {
                if old != new { changed(old, new) }
            } else {
                changed(new, new)
            }
        }
        view.leftEnd = {
            // Set to the end again, it brings the end back.
            binding.wrappedValue = ScrollPosition()
            coordinator.position = binding.wrappedValue
        }
        view.selectionView.hooks = selection
        view.update(root: root(context), roomAbove: roomAbove, topCover: topCover)
        if position != coordinator.position {
            // The first one is the end, where the view starts anyway.
            let first = coordinator.position == nil
            coordinator.position = position
            if !first, position.edge == .bottom { view.scrollToEnd(animated: context.transaction.animation != nil) }
        }
    }

    private func root(_ context: Context) -> AnyView {
        let coordinator = context.coordinator
        return AnyView(
            content
                // At its own height, whatever the view's: that height makes the view's.
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { coordinator.view?.contentHeight = $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .environment(\.self, context.environment)
        )
    }
}

/// Under the field, what SwiftUI's soft scroll edge shows there: the rows
/// at a tenth of their strength. No line over it: one ran the pane's
/// whole width above the field, for nothing. It stays still, so it costs
/// nothing as the rows move.
struct AppKitListShade: View {
    let height: CGFloat
    let surface: Color

    var body: some View {
        Rectangle().fill(surface.opacity(0.92))
            .frame(height: height)
            .allowsHitTesting(false)
    }
}

/// The scroll view, with the rows in it as one SwiftUI view.
final class AppKitListView: NSScrollView {
    var moved: (ScrollGeometry) -> Void = { _ in }
    /// Scrolled away from the end.
    var leftEnd: () -> Void = {}
    /// The rows' height, as SwiftUI lays them out at the view's width.
    var contentHeight: CGFloat = 0 {
        didSet { if contentHeight != oldValue { fit() } }
    }

    private let host: NSHostingView<AnyView>
    private let clip = AppKitListClip()
    private let document = AppKitListDocument()
    private let motion = AppKitListMotion()
    let selectionView = SelectionView()
    private var roomAbove: CGFloat = 0
    private var bottomInset: CGFloat = 0
    private var topCover: CGFloat = 0
    private var topInset: CGFloat = 0
    private var fitting = false
    /// The list moving itself (to the end, into a new size), not the
    /// person: the rows of a turn can come for minutes, and what waits
    /// while the rows move would wait all that time.
    private var following = false
    /// At the end, as the list counts it (60 points or less from it): rows
    /// that come, or a change in the room under the field, keep it there.
    private var atEnd = true
    private var reportedAtEnd = true
    private var reportSoon = false
    private var observer: NSObjectProtocol?
    /// Sees each press in the window before it goes anywhere. SwiftUI finds
    /// the row under a click from where the rows last heard they were: while
    /// they wait (`AppKitListClip`), a click right after a scroll went to the
    /// row that was there before it. They hear it first.
    private var pressMonitor: Any?
    /// A move to the end that shows (the arrow): from where, since when.
    private var glide: (from: CGFloat, start: CFTimeInterval)?
    private var glideLink: CADisplayLink?
    /// A step of the glide, not of the person's scroll, which stops it.
    private var gliding = false

    init(root: AnyView) {
        AppKitListHooks.install()
        host = NSHostingView(rootView: root)
        // Sized by the scroll view, not by what SwiftUI would like; the
        // window's safe area has no say in it.
        host.sizingOptions = []
        host.safeAreaRegions = []
        super.init(frame: .zero)
        clip.willScroll = { [weak self] in self?.willScroll() }
        clip.isMoving = { [motion] in motion.moving }
        clip.isFollowing = { [weak self] in self?.following ?? false }
        // Weak: the clip view already holds the motion.
        motion.stopped = { [weak clip] in clip?.caughtUp() }
        contentView = clip
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        automaticallyAdjustsContentInsets = false
        documentView = document
        contentView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopGlide()
        if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
        pressMonitor = nil
        guard window != nil else { return }
        // Ups and drags too: a mouse that smooths its wheel (Mos) can still
        // move the rows between a click's down and its up.
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                              .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]
        pressMonitor = NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
            if let self, event.window === window { pressed() }
            return event
        }
    }

    /// A press in the list's window: the rows hear where they are first.
    func pressed() {
        clip.caughtUp()
    }

    func update(root: AnyView, roomAbove room: CGFloat, topCover cover: CGFloat) {
        host.rootView = root
        roomAbove = room
        topCover = cover.rounded()
        fit()
        selectionView.contentChanged()
    }

    func scrollToEnd(animated: Bool) {
        // At the end already, it moves there at once: the rows that called
        // it aren't in the rows' height yet, so an animation would aim above
        // them and pull the rows back up after `fit` brought them in.
        let shows = animated && !atEnd
        atEnd = true
        if shows {
            glide = (clip.bounds.minY, CACurrentMediaTime())
            if glideLink == nil {
                let link = displayLink(target: self, selector: #selector(glided(_:)))
                link.add(to: .main, forMode: .common)
                glideLink = link
            }
        } else {
            stopGlide()
            let was = following
            following = true
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: endY))
            following = was
            reflectScrolledClipView(clip)
        }
    }

    /// The clip view's origin at the end. Worked out here: the clip view's
    /// own limit lags behind a document that just grew.
    private var endY: CGFloat {
        max(0, document.frame.height + bottomInset - clip.bounds.height)
    }

    /// A frame of the glide: toward where the end is now, since rows can
    /// come while it runs.
    @objc private func glided(_ link: CADisplayLink) {
        guard let glide else { return stopGlide() }
        // From the time gone by: frames stop while the window is hidden.
        let t = min(1, (CACurrentMediaTime() - glide.start) / 0.3)
        let eased = glide.from + (endY - glide.from) * (1 - pow(1 - t, 3))
        // Never back up, never past the end.
        let y = min(endY, max(clip.bounds.minY, eased))
        gliding = true
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        gliding = false
        reflectScrolledClipView(clip)
        if t == 1 { stopGlide() }
    }

    private func stopGlide() {
        glide = nil
        glideLink?.invalidate()
        glideLink = nil
    }

    override func tile() {
        super.tile()
        fit()
    }

    /// The rows at the clip view's width and at their own height; the room
    /// under the field, and over the rows while Find's bar covers their top.
    private func fit() {
        let width = contentView.bounds.width
        guard width > 0, !fitting else { return }
        fitting = true
        defer { fitting = false }
        // Laid out first at its width: at none, every line of a long
        // conversation would be measured for nothing.
        if host.superview == nil {
            document.addSubview(host)
            document.addSubview(selectionView, positioned: .above, relativeTo: host)
            document.selection = selectionView
        }
        let size = NSSize(width: width, height: max(ceil(contentHeight), 1))
        let inset = roomAbove > 0 ? max(0, (frame.height - roomAbove).rounded()) : 0
        guard document.frame.size != size || host.frame.size != size || inset != bottomInset || topCover != topInset else { return }
        let follow = atEnd
        // AppKit moves the clip view into the new bounds itself.
        let was = following
        following = true
        defer { following = was }
        if inset != bottomInset || topCover != topInset {
            let uncovered = topCover < topInset
            bottomInset = inset
            topInset = topCover
            contentInsets = NSEdgeInsets(top: topCover, left: 0, bottom: inset, right: 0)
            // Out from under a bar that went: the rows' top no further down than the list's.
            if uncovered {
                clip.scroll(to: clip.constrainBoundsRect(clip.bounds).origin)
                reflectScrolledClipView(clip)
            }
        }
        document.setFrameSize(size)
        host.frame = document.bounds
        selectionView.frame = document.bounds
        selectionView.contentChanged()
        if follow { scrollToEnd(animated: false) }
        report()
    }

    /// The clip view about to move. The person's scroll stops a glide.
    private func willScroll() {
        if !following, !gliding { stopGlide() }
        step()
    }

    /// A step of a scroll: the rows move.
    private func step() {
        if !following { motion.step() }
    }

    private func scrolled() {
        step()
        atEnd = document.frame.height + bottomInset - contentView.bounds.maxY <= 60
        report()
    }

    /// Tells the list where it is, once the change under way is over:
    /// SwiftUI's state can't change while SwiftUI updates its views.
    private func report() {
        guard !reportSoon else { return }
        reportSoon = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            reportSoon = false
            if reportedAtEnd, !atEnd { leftEnd() }
            reportedAtEnd = atEnd
            let clip = contentView.bounds
            moved(ScrollGeometry(contentOffset: CGPoint(x: 0, y: clip.minY),
                                 contentSize: CGSize(width: clip.width, height: document.frame.height + bottomInset),
                                 contentInsets: EdgeInsets(top: topInset, leading: 0, bottom: bottomInset, trailing: 0),
                                 containerSize: clip.size))
        }
    }
}

/// The rows on the move: from a scroll's first step until 0.15 s after
/// its last.
@MainActor final class AppKitListMotion {
    private(set) var moving = false
    private var last: CFTimeInterval = 0
    private var waiting = false
    var stopped: () -> Void = {}

    func step() {
        last = CACurrentMediaTime()
        moving = true
        guard !waiting else { return }
        waiting = true
        wait(0.15)
    }

    private func wait(_ delay: CFTimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            let still = CACurrentMediaTime() - last
            if still < 0.15 { return wait(0.15 - still) }
            waiting = false
            moving = false
            stopped()
        }
    }
}

/// The clip view. A scroll moves its bounds, and AppKit then tells each
/// view under it that cares where it is in the window: the scroll view of
/// each code or diff box, tooltips, focus rings, SwiftUI's hover and
/// glass. On each frame that cost more than the rest of the scroll put
/// together (2026-11-18, every step open: ~7 ms a frame, ~1 without it).
/// While the rows move, it waits; once they stop, they hear it once.
/// SwiftUI finds the row under a click from it too: a press in the window
/// makes them hear it at once (`AppKitListView.pressMonitor`).
final class AppKitListClip: NSClipView {
    var willScroll: () -> Void = {}
    var isMoving: () -> Bool = { false }
    /// The list moving itself: to the end as rows come, into a new size.
    var isFollowing: () -> Bool = { false }
    private var skipped = false
    private var placing = false

    override func scroll(to newOrigin: NSPoint) {
        // Before the move, so that its first step waits too.
        willScroll()
        // AppKit's own move shows the scroll bar a moment, as a scroll by
        // hand does; the list's own moves leave it hidden, or it would show
        // with each row of a turn. AppKit's correction after the rows'
        // height changes comes this way too.
        guard isFollowing() else { return super.scroll(to: newOrigin) }
        placing = true
        setBoundsOrigin(newOrigin)
        placing = false
        (superview as? NSScrollView)?.reflectScrolledClipView(self)
    }

    /// Where the list's own move puts it: the limit AppKit works out lags
    /// behind rows that just grew (`AppKitListView.endY`), and AppKit's
    /// own move never asks it.
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        placing ? proposedBounds : super.constrainBoundsRect(proposedBounds)
    }

    /// Whether AppKit's notice waits (see `AppKitListHooks`).
    func holdsFocus() -> Bool {
        guard isMoving() else { return false }
        skipped = true
        return true
    }

    /// The rows stopped: tell them where they are.
    func caughtUp() {
        guard skipped else { return }
        skipped = false
        AppKitListHooks.invalidateFocus?(self)
    }
}

/// AppKit methods outside its public API that the list's views override
/// (read on macOS 27.2). Each is added only if AppKit's own takes and gives
/// what it did there; if not, it is left out and AppKit does as it always
/// did, only slower.
@MainActor enum AppKitListHooks {
    /// AppKit's own, for the clip view once the rows stop.
    private(set) static var invalidateFocus: ((NSView) -> Void)?

    static func install() { _ = installed }

    private static let installed: Void = {
        // A scroll's step: AppKit tells each view under the clip view where
        // it is in the window (`AppKitListClip`).
        add(AppKitListClip.self, "_invalidateFocus", "v16@0:8") { imp, sel in
            let call = unsafeBitCast(imp, to: (@convention(c) (NSView, Selector) -> Void).self)
            invalidateFocus = { call($0, sel) }
            let block: @convention(block) (AppKitListClip) -> Void = { clip in
                if !clip.holdsFocus() { call(clip, sel) }
            }
            return block
        }
        // The safe area AppKit works out for each view from its place in
        // the window, and works out again whenever what it read changes:
        // the clip view's bounds, on each frame of a scroll, for each view
        // inside that asked (the scroll view of each code or diff box above
        // all, which then lays out again). The rows have no use for it (the
        // host ignores it), so none passes through the rows' document.
        // 2026-11-18, every step open: ~1 ms a frame rather than ~2.6.
        add(AppKitListDocument.self, "computedSafeAreaInsets", "{NSEdgeInsets=dddd}16@0:8") { _, _ in
            let block: @convention(block) (NSView) -> NSEdgeInsets = { _ in NSEdgeInsetsZero }
            return block
        }
    }()

    /// Adds `make`'s block to `cls` as its own `name`, given the method
    /// its superclass has and the selector.
    private static func add(_ cls: AnyClass, _ name: String, _ types: String, _ make: (IMP, Selector) -> Any) {
        let sel = NSSelectorFromString(name)
        guard let superclass = class_getSuperclass(cls), let method = class_getInstanceMethod(superclass, sel),
              let found = method_getTypeEncoding(method), String(cString: found) == types
        else { return }
        let block = make(method_getImplementation(method), sel)
        class_addMethod(cls, sel, imp_implementationWithBlock(block as AnyObject), types)
    }
}

/// The rows' place in the scroll view, laid out from the top.
final class AppKitListDocument: NSView {
    // Asked many times a frame as AppKit works out where views are; the
    // main-actor check that Swift adds to an isolated getter cost more than
    // the answer.
    nonisolated override var isFlipped: Bool { true }

    /// A scroll up or down over a box that scrolls only sideways (code, a
    /// diff, a wide table) moves the conversation, as in SwiftUI's scroll
    /// view; the box keeps those that go sideways. A trackpad gesture goes
    /// all one way, the way its first move went, even when a box comes
    /// under the pointer halfway. A press over one of the rows' texts goes
    /// to the selection across them (`SelectionView`), which then gets the
    /// drag and the release too.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let event = NSApp.currentEvent, let hit, hit !== self else { return hit }
        switch event.type {
        case .scrollWheel:
            return Self.upOrDown(event) && Self.inSidewaysBox(hit, under: self) ? self : hit
        case .leftMouseDown, .rightMouseDown:
            if let selection, selection.takes(hit) { return selection }
            return hit
        default:
            return hit
        }
    }

    /// Over the rows, takes the presses over their texts.
    weak var selection: SelectionView?

    private static var gestureUpOrDown: Bool?
    private static var lastEvent: TimeInterval = 0

    private static func upOrDown(_ event: NSEvent) -> Bool {
        let dx = abs(event.scrollingDeltaX), dy = abs(event.scrollingDeltaY)
        // A mouse wheel's step, on its own.
        guard !event.phase.isEmpty || !event.momentumPhase.isEmpty else { return dy >= dx }
        // A new gesture; or one whose start went by elsewhere, after a pause.
        if event.phase.contains(.mayBegin) || event.phase.contains(.began) || event.timestamp - lastEvent > 0.25 {
            gestureUpOrDown = nil
        }
        lastEvent = event.timestamp
        if gestureUpOrDown == nil, dx + dy > 0 { gestureUpOrDown = dy >= dx }
        return gestureUpOrDown ?? true
    }

    private static func inSidewaysBox(_ view: NSView, under top: NSView) -> Bool {
        var view: NSView? = view
        while let current = view, current !== top {
            if let scroll = current as? NSScrollView {
                return (scroll.documentView?.frame.height ?? 0) <= scroll.contentView.bounds.height + 1
            }
            view = current.superview
        }
        return false
    }
}
