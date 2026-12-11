import HerdrKit
import SwiftUI

/// The window's top row, in the title's place: the shown space's tabs, then
/// the pane buttons, the starred agents and the +; before the tabs, Back
/// and Forward once the sidebar is hidden. The shown tab sits
/// on glass, which slides to the next tab shown. Drag a tab along the strip
/// to move it.
struct TabStrip: View {
    @Environment(AppModel.self) private var model
    let space: SpaceItem
    /// On the card, in the terminals' light or dark; else on the window's
    /// frame, in the window's.
    let onCard: Bool

    /// A button of the row's glass groups, as big as the toolbar's were.
    static let button = CGSize(width: 32, height: 28)

    var body: some View {
        HStack(spacing: 4) {
            // Back and Forward, while the sidebar is hidden: shown, the
            // toolbar has them over it (`HistoryButton`), and its column
            // takes them along when it goes.
            if !model.sidebarVisible {
                HStack(spacing: 0) {
                    let (back, forward) = (model.canGoBack, model.canGoForward)
                    Button { model.goBack() } label: { actionIcon("chevron.left").opacity(back ? 1 : 0.35) }
                        .buttonStyle(.borderless)
                        .disabled(!back)
                        .help("Back (⌘[)")
                    Button { model.goForward() } label: { actionIcon("chevron.right").opacity(forward ? 1 : 0.35) }
                        .buttonStyle(.borderless)
                        .disabled(!forward)
                        .help("Forward (⌘])")
                }
                .padding(.horizontal, 2)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.leading, 8)
                // The sidebar's button, after them as over the sidebar: a
                // capsule like the row's others while the sidebar is hidden.
                Button {
                    withAnimation(.smooth(duration: 0.3)) { model.view.sidebarVisible = true }
                } label: { actionIcon("sidebar.left") }
                    .buttonStyle(.borderless)
                    .help("Show Sidebar")
                    .accessibilityLabel("Show Sidebar")
                    .padding(.horizontal, 2)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(.leading, 4)
            }
            if model.prefs.showsTabBar {
                SpaceTabs(space: space)
                    .id(space.id)
                    // All the room the tabs need before the space after them.
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
            // What the title's line said when herdr-core isn't there.
            if let note = linkNote {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            // The splits on a piece of glass of their own, then the starred
            // agents and the + on another, as the toolbar groups its buttons.
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    Button { model.split(.row) } label: { actionIcon("rectangle.split.2x1") }
                        .buttonStyle(.borderless)
                        .help("Split Right (⌘D)")
                    Button { model.split(.column) } label: { actionIcon("rectangle.split.1x2") }
                        .buttonStyle(.borderless)
                        .help("Split Down (⇧⌘D)")
                }
                .padding(.horizontal, 2)
                .glassEffect(.regular.interactive(), in: .capsule)
                HStack(spacing: 0) {
                    FavoriteAgents(space: space)
                    NewTabButton(space: space)
                }
                .padding(.horizontal, 2)
                .glassEffect(.regular.interactive(), in: .capsule)
                // The mods' sidebar: the row's last button, as the sidebar's
                // own is among its first. A column of the window has the
                // button in it once shown (`ModSidebarHeader`); a floating
                // panel sits under the row, and its button stays here.
                if Mods.shared.panel != nil, !Mods.shared.sidebarShown {
                    Button { Mods.shared.togglePanel() } label: { actionIcon("sidebar.right") }
                        .buttonStyle(.borderless)
                        .help(Mods.shared.panelShown ? "Hide Mods Sidebar (⌥⌘B)" : "Show Mods Sidebar (⌥⌘B)")
                        .accessibilityLabel("Mods Sidebar")
                        .padding(.horizontal, 2)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .contextMenu { ModSidebarStyleMenu() }
                }
            }
            // In a change of the sidebar's style the button leaves this row
            // or comes back to it: the others take its room over the same
            // time as the column slides, not in one jump.
            .animation(Mods.shared.crossing ? .smooth(duration: 0.3) : nil, value: Mods.shared.sidebarShown)
            .padding(.trailing, 8)
        }
        .frame(height: 34)
        .modifier(SchemeOf(theme: onCard ? model.prefs.theme.isDark : nil))
    }

    private var linkNote: String? {
        switch model.link {
        case .connected: nil
        case .connecting: "Connecting…"
        case .installing: "Installing herdr-core…"
        case .failed: "herdr-core isn't responding"
        case .missing, .installFailed: "herdr-core isn't installed"
        }
    }

    /// As bright as the toolbar's own buttons: a gray icon read as a button
    /// turned off. The color itself, since a borderless button dims
    /// `.primary`; and borderless, since a plain button's `contextMenu`
    /// did not open at each right click.
    private func actionIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .foregroundStyle(Color.primary)
            .frame(width: Self.button.width, height: Self.button.height)
            .contentShape(Rectangle())
    }
}

/// Each space owns its measurements, scroll position and selection animation.
private struct SpaceTabs: View {
    @Environment(AppModel.self) private var model
    let space: SpaceItem
    @Namespace private var selection
    @State private var drag: TabDrag?
    /// Where each tab's chip sits in the strip.
    @State private var frames: [String: CGRect] = [:]
    /// The chips' width, padding included: the strip takes no more, so the
    /// row past the last tab still drags the window.
    @State private var tabsWidth: CGFloat?
    /// The strip's ends past which more tabs wait: they fade out there
    /// rather than stop short.
    @State private var hidden = HiddenEnds()
    /// The strip's scroll view, which follows the shown tab.
    @State private var scroll = StripScroll()
    /// What the strip last brought into view.
    @State private var followed = Followed()

    private static let spacing: CGFloat = 3
    /// The room before the first tab and after the last.
    fileprivate static let inset: CGFloat = 8
    /// How far in from an end the tabs fade out.
    fileprivate static let fade: CGFloat = 28

    var body: some View {
        let active = model.activeTab(in: space)?.id
        return ScrollView(.horizontal) {
            HStack(spacing: Self.spacing) {
                ForEach(Array(space.tabs.enumerated()), id: \.element.id) { index, tab in
                    let dragged = drag?.id == tab.id
                    TabChip(space: space, tab: tab, index: index, active: tab.id == active)
                        .matchedGeometryEffect(id: tab.id, in: selection)
                        .simultaneousGesture(dragGesture(for: tab, at: index))
                        // Lift the chip above the titles it crosses.
                        .glassEffect(dragged ? .regular : .identity, in: .capsule)
                        .animation(nil, value: dragged)
                        .offset(x: drag?.offset(of: index, spacing: Self.spacing) ?? 0)
                        // Outside the offset, measure the unshifted slot for scrolling and reordering.
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TabDrag.strip)) } action: { old, new in
                            frames[tab.id] = new
                            let shown = tab.id == followed.tab && space.id == followed.space
                            if shown { scroll.shownChip = chip(at: new) }
                            if let wait = scroll.waiting, wait.tab == tab.id {
                                DispatchQueue.main.async { follow(wait) }
                            } else if shown, scroll.shows(chip(at: old)) {
                                // The shown tab grew or moved (a new title, a tab
                                // before it): it stays in view if it was.
                                DispatchQueue.main.async { follow(Waiting(tab: tab.id, slide: true)) }
                            }
                        }
                        .zIndex(dragged ? 1 : 0)
                        // The others step aside; the dragged one stays under the pointer.
                        .animation(dragged ? nil : .easeOut(duration: 0.15), value: drag?.to)
                }
            }
            // Follow the chip in the same layout pass. Only a change of
            // selection slides the glass independently of the chip.
            .background {
                if let active {
                    Color.clear
                        .glassEffect(.regular, in: .capsule)
                        .matchedGeometryEffect(id: active, in: selection, isSource: false)
                        .animation(.smooth(duration: 0.3), value: active)
                        // While lifted, the chip supplies its own glass.
                        // Keep this one in place for the handoff at drop.
                        .opacity(drag?.id == active ? 0 : 1)
                        .animation(nil, value: drag?.id)
                }
            }
            .coordinateSpace(.named(TabDrag.strip))
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 4)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tabsWidth = $0 }
            .background { WheelTurnsSideways(scroll: scroll) }
        }
        .scrollIndicators(.never)
        .onScrollGeometryChange(for: HiddenEnds.self) { geometry in
            let shown = geometry.visibleRect
            return HiddenEnds(leading: shown.minX > 0.5, trailing: shown.maxX < geometry.contentSize.width - 0.5)
        } action: { _, ends in
            withAnimation(.easeOut(duration: 0.15)) { hidden = ends }
        }
        // The shown tab stays in view, whatever showed it (a click, a key,
        // the sidebar, Back), and again when a pane is brought into view from
        // elsewhere: the strip scrolls no further than it takes, clear of the
        // fades. It slides as the glass does within a space; in another, or
        // when the strip appears, it is there at once.
        .onChange(of: Followed(space: space.id, tab: tabToShow, reveal: model.revealTick), initial: true) { _, now in
            // The strip can hear of a change before it has the space's
            // tabs: it waits for them.
            guard let tab = now.tab, now.space == model.activeSpace?.id, now != followed else { return }
            let slide = followed.space == now.space
            followed = now
            // Once laid out: the shown tab's title turns bold, which widens the strip.
            DispatchQueue.main.async { follow(Waiting(tab: tab, slide: slide)) }
        }
        .mask { fadeMask }
        .frame(maxWidth: tabsWidth ?? .infinity)
    }

    /// The space's shown tab, once the strip has it; nil while it is on its way.
    private var tabToShow: String? {
        guard let id = model.view.activeTab[space.id] else { return space.tabs.first?.id }
        return space.tabs.contains { $0.id == id } ? id : nil
    }

    /// Brings the tab into view, or waits until the strip can.
    private func follow(_ wait: Waiting) {
        let place = frames[wait.tab].map(chip(at:))
        scroll.shownChip = place
        if let place, scroll.show(place, slide: wait.slide) {
            scroll.waiting = nil
        } else {
            scroll.waiting = Waiting(tab: wait.tab, slide: wait.slide, chip: place)
        }
    }

    /// Where a chip sits in the scroll view's points.
    private func chip(at frame: CGRect) -> ClosedRange<CGFloat> {
        frame.minX + Self.inset ... frame.maxX + Self.inset
    }

    /// Opaque, but for a fade at each end with tabs past it.
    private var fadeMask: some View {
        HStack(spacing: 0) {
            fadeEnd(from: .leading, faded: hidden.leading)
            Color.black
            fadeEnd(from: .trailing, faded: hidden.trailing)
        }
    }

    private func fadeEnd(from edge: UnitPoint, faded: Bool) -> some View {
        ZStack {
            LinearGradient(colors: [.clear, .black], startPoint: edge, endPoint: edge == .leading ? .trailing : .leading)
            // Covers the fade while no tab waits past this end.
            Color.black.opacity(faded ? 0 : 1)
        }
        .frame(width: Self.fade)
    }

    private func dragGesture(for tab: LayoutTab, at index: Int) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(TabDrag.strip))
            .onChanged { value in
                let ids = space.tabs.map(\.id)
                if drag == nil {
                    let placed = ids.compactMap { frames[$0] }
                    guard placed.count == ids.count, ids.indices.contains(index) else { return }
                    drag = TabDrag(id: tab.id, from: index, frames: placed, places: model.places(of: tab, in: space))
                }
                // The tabs changed meanwhile (another screen): let go.
                guard drag?.frames.count == ids.count else {
                    drag = nil
                    return
                }
                drag?.follow(value.translation.width)
            }
            .onEnded { _ in
                guard let d = drag else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    drag = nil
                    if d.to != d.from { model.moveTab(d.id, in: space, to: d.to) }
                }
                model.select(tab: tab, in: space)
            }
    }
}

/// A mouse wheel turned up or down over the strip moves the tabs sideways:
/// the strip's scroll view only scrolls sideways and drops the rest. A
/// sideways wheel and a trackpad's swipes reach it as they are.
private struct WheelTurnsSideways: NSViewRepresentable {
    /// Where the strip finds its scroll view through this one.
    let scroll: StripScroll

    func makeNSView(context: Context) -> Catcher {
        let view = Catcher()
        view.scroll = scroll
        scroll.inside = view
        return view
    }

    func updateNSView(_ view: Catcher, context: Context) {
        view.scroll = scroll
        scroll.inside = view
    }

    /// Inside the strip's scroll view, which it finds above it.
    final class Catcher: NSView {
        private var monitor: Any?
        private var observers: [NSObjectProtocol] = []
        weak var scroll: StripScroll?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard window != nil else { return }
            // The scroll view gets its width after SwiftUI gives it one:
            // a tab to bring into view waits for it.
            for view in [enclosingScrollView?.contentView, enclosingScrollView?.documentView].compactMap({ $0 }) {
                view.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scroll?.resized() }
                })
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return turn(event)
            }
        }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        /// nil once the strip has moved.
        private func turn(_ event: NSEvent) -> NSEvent? {
            // A trackpad's or a Magic Mouse's swipe comes in phases: left as it is.
            guard event.phase.isEmpty, event.momentumPhase.isEmpty,
                  abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
                  let window, event.window === window,
                  let scroll = enclosingScrollView, !scroll.isHiddenOrHasHiddenAncestor,
                  scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)),
                  let tabs = scroll.documentView
            else { return event }
            let clip = scroll.contentView
            guard tabs.frame.width > clip.bounds.width else { return event }
            // A wheel that turns in steps counts in lines; a smooth one, in points.
            let step = event.hasPreciseScrollingDeltas ? 1 : scroll.horizontalLineScroll
            // Down brings in the tabs on the right, as it brings in what is below.
            var shown = clip.bounds
            shown.origin.x -= event.scrollingDeltaY * step
            clip.scroll(to: clip.constrainBoundsRect(shown).origin)
            scroll.reflectScrolledClipView(clip)
            return nil
        }
    }
}

/// The terminals' light or dark, for the text and the glass on their color;
/// nil: the window's own, left as it is.
private struct SchemeOf: ViewModifier {
    let theme: Bool?

    func body(content: Content) -> some View {
        if let dark = theme {
            content.environment(\.colorScheme, dark ? .dark : .light)
        } else {
            content
        }
    }
}

/// Which ends of the strip have tabs past them, out of view.
private struct HiddenEnds: Equatable {
    var leading = false
    var trailing = false
}

/// The strip's scroll view, moved here rather than through SwiftUI: a
/// `ScrollViewReader` slide was dropped one time in two when the shown tab's
/// title turned bold, which widens the strip by a point.
private final class StripScroll {
    /// A view in the strip, set once it is made.
    weak var inside: NSView?
    /// A tab to bring into view once the strip can (`show`).
    var waiting: Waiting?

    /// Where the shown tab's chip sits, kept up to date.
    var shownChip: ClosedRange<CGFloat>?
    /// The strip's width when last seen.
    private var width: CGFloat?

    /// The scroll view or the tabs changed width: a tab waiting with its
    /// place shows now, and the shown tab stays in view if it was (at
    /// launch the strip starts much wider).
    func resized() {
        guard let clip = inside?.enclosingScrollView?.contentView else { return }
        let before = width
        width = clip.bounds.width
        if let wait = waiting, let chip = wait.chip {
            if show(chip, slide: wait.slide) { waiting = nil }
        } else if let chip = shownChip, let before, abs(before - clip.bounds.width) > 0.5 {
            var was = shown(clip)
            was.size.width = before
            if chip.lowerBound >= was.minX - 0.5, chip.upperBound <= was.maxX + 0.5 { _ = show(chip, slide: false) }
        }
    }

    /// Where a slide takes the strip, while it runs.
    private var heading: (x: CGFloat, until: Date)?

    /// What the strip shows, or will once its slide ends.
    private func shown(_ clip: NSClipView) -> CGRect {
        var shown = clip.bounds
        if let heading, heading.until > .now { shown.origin.x = heading.x }
        return shown
    }

    /// Whether `chip` (the strip's points) shows whole, under a fade or
    /// not; true while the tabs all fit.
    func shows(_ chip: ClosedRange<CGFloat>) -> Bool {
        guard let scroll = inside?.enclosingScrollView, let tabs = scroll.documentView else { return false }
        let shown = shown(scroll.contentView)
        return tabs.frame.width <= shown.width || (chip.lowerBound >= shown.minX - 0.5 && chip.upperBound <= shown.maxX + 0.5)
    }

    /// Scrolls so that `chip` (the strip's points) shows clear of the fades,
    /// no further than it takes; its start, if it is wider than the strip.
    /// False until that is done: no scroll view yet, the tabs all fit (as
    /// they seem to at launch, before the strip gets its width), or the
    /// scroll view isn't as wide as the tabs yet (it follows SwiftUI a step
    /// behind: it scrolls as far as it can meanwhile).
    func show(_ chip: ClosedRange<CGFloat>, slide: Bool) -> Bool {
        guard let scroll = inside?.enclosingScrollView, let tabs = scroll.documentView,
              tabs.frame.width > scroll.contentView.bounds.width
        else { return false }
        let clip = scroll.contentView
        width = clip.bounds.width
        var shown = shown(clip)
        let from = shown.minX
        let fade = SpaceTabs.fade
        if chip.upperBound + fade > shown.maxX { shown.origin.x = chip.upperBound + fade - shown.width }
        if chip.lowerBound - fade < shown.minX { shown.origin.x = chip.lowerBound - fade }
        let origin = clip.constrainBoundsRect(shown).origin
        let held = chip.upperBound + SpaceTabs.inset <= tabs.frame.width + 1
        if abs(origin.x - from) > 0.5 {
            // A new slide, or none, takes over from one that runs.
            heading = slide ? (origin.x, .now + 0.3) : nil
            NSAnimationContext.runAnimationGroup { context in
                context.duration = slide ? 0.3 : 0
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(origin)
            }
            scroll.reflectScrolledClipView(clip)
        }
        return held
    }
}

/// What the strip brings into view: a space's shown tab, again at each
/// pane brought into view from elsewhere (`AppModel.revealTick`).
private struct Followed: Equatable {
    var space: String?
    var tab: String?
    var reveal = 0
}

/// A tab the strip brings into view, sliding or at once.
private struct Waiting {
    let tab: String
    let slide: Bool
    /// Where its chip sits, once it has a place.
    var chip: ClosedRange<CGFloat>?
}

/// A tab being dragged along the strip.
private struct TabDrag: Equatable {
    nonisolated static let strip = "tab strip"

    let id: String
    let from: Int
    /// Where the chips sat when the drag began, in tab order.
    let frames: [CGRect]
    /// The places it may take: a pinned tab among the pinned ones, another
    /// after them.
    let places: ClosedRange<Int>
    var dx: CGFloat = 0
    /// Where the tab lands if dropped now.
    var to: Int

    init(id: String, from: Int, frames: [CGRect], places: ClosedRange<Int>) {
        self.id = id
        self.from = from
        self.frames = frames
        // Out of its places already (tabs moved from herdr-app): anywhere,
        // and the move itself puts it back among its own.
        self.places = places.contains(from) && frames.indices.contains(places.upperBound) ? places : 0 ... max(0, frames.count - 1)
        to = from
    }

    /// Follows the pointer, inside its places on the strip; the tab lands
    /// past each tab whose middle its leading edge passed.
    mutating func follow(_ x: CGFloat) {
        guard frames.indices.contains(places.lowerBound), frames.indices.contains(places.upperBound) else { return }
        let (first, last) = (frames[places.lowerBound], frames[places.upperBound])
        let me = frames[from]
        dx = min(max(x, first.minX - me.minX), last.maxX - me.maxX)
        let passedRight = frames.indices.filter { $0 > from && frames[$0].midX < me.maxX + dx }.count
        let passedLeft = frames.indices.filter { $0 < from && frames[$0].midX > me.minX + dx }.count
        to = min(max(from + passedRight - passedLeft, places.lowerBound), places.upperBound)
    }

    /// How far the chip at `index` moves: the dragged one follows the
    /// pointer, the ones it passed step aside.
    func offset(of index: Int, spacing: CGFloat) -> CGFloat {
        if index == from { return dx }
        let room = frames[from].width + spacing
        if from < to, index > from, index <= to { return -room }
        if to < from, index >= to, index < from { return room }
        return 0
    }
}

/// Back or Forward through the tabs shown before, of any space, as a button
/// of the toolbar: over the sidebar, between the window's buttons and the
/// sidebar's. It reads the history itself: a tab switch draws it alone
/// again, not the toolbar.
struct HistoryButton: View {
    let model: AppModel
    let forward: Bool

    var body: some View {
        Button {
            if forward { model.goForward() } else { model.goBack() }
        } label: {
            Label(forward ? "Forward" : "Back", systemImage: forward ? "chevron.right" : "chevron.left")
        }
        .disabled(!(forward ? model.canGoForward : model.canGoBack))
        .help(forward ? "Forward (⌘])" : "Back (⌘[)")
    }
}

struct TabChip: View {
    @Environment(AppModel.self) private var model
    let space: SpaceItem
    let tab: LayoutTab
    let index: Int
    let active: Bool
    @State private var hovering = false

    var body: some View {
        let attention = model.attention(of: model.addresses(of: tab, in: space))
        let subtitle = model.subtitle(of: tab, in: space)
        HStack(spacing: 6) {
            // As herdr-app: the program's icon first, the state after the name.
            if let program = model.programKey(of: tab, in: space) {
                ProgramIcon(key: program, size: 14)
                    .foregroundStyle(.secondary)
            }
            Text(model.title(of: tab, index: index))
                .fontWeight(active ? .semibold : .regular)
                .lineLimit(1)
            if tab.name.isEmpty, !subtitle.isEmpty {
                Text(cleanTitle(subtitle, fallback: subtitle))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 180, alignment: .leading)
            }
            StateMark(attention: attention, asleep: model.sleepers.anyAsleep(model.addresses(of: tab, in: space)))
            Button {
                model.select(tab: tab, in: space)
                model.closeTab(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.borderless)
            .opacity(hovering ? 1 : 0)
            .help("Close Tab (⌘W)")
            // A pinned tab's mark, where the close button comes under the pointer.
            .background {
                if model.isPinned(tab, in: space) {
                    PinMark()
                        .opacity(hovering ? 0 : 1)
                }
            }
        }
        .font(.callout)
        .padding(.leading, 11)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        // The shown tab sits on the strip's glass; another lights up under the pointer.
        .background(Color.primary.opacity(!active && hovering ? 0.07 : 0), in: .capsule)
        .contentShape(.capsule)
        .onHover { hovering = $0 }
        // Closed where it is, as a browser does: not shown first.
        .onMiddleClick { model.closeTab(tab.id, in: space) }
        // Shown at the first click; the second of a double click renames it.
        // A double-tap gesture would hold each click back for the
        // double-click time, half a second, to rule out a second one.
        .onTapGesture {
            model.select(tab: tab, in: space)
            if NSApp.currentEvent?.clickCount == 2 {
                model.renaming = .tab(Place(space.machine, tab.id), tab.name)
            }
        }
        .contextMenu {
            TabMenuItems(space: space, tab: tab, addresses: model.addresses(of: tab, in: space), selects: true)
            // Among the pinned tabs, or among the others.
            let places = model.places(of: tab, in: space)
            if index > places.lowerBound {
                Button("Move Left") { model.moveTab(tab.id, in: space, to: index - 1) }
            }
            if index < places.upperBound {
                Button("Move Right") { model.moveTab(tab.id, in: space, to: index + 1) }
            }
            SleepMenuItems(addresses: model.addresses(of: tab, in: space))
            Divider()
            Button("Close Tab", role: .destructive) {
                model.select(tab: tab, in: space)
                model.closeTab(tab.id)
            }
        }
        .help(subtitle)
    }
}
