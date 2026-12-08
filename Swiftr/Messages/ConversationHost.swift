import AppKit
import SwiftUI

/// A Claude pane shown as a conversation. Its view stays with its feed
/// while the pane is out of sight (`MessageFeeds`), as a terminal's view
/// stays with its session: back on the tab, the conversation shows sooner,
/// scrolled where it was left. Made again, it would lay out every message
/// first, a few hundred milliseconds for a long conversation.
struct ConversationHost: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let address: String
    let paneID: String
    let pane: PaneContext

    func makeNSView(context: Context) -> ConversationContainer {
        ConversationContainer()
    }

    func updateNSView(_ container: ConversationContainer, context: Context) {
        container.show(ConversationRoot(model: model, address: address, paneID: paneID, pane: pane), feeds: model.feeds)
    }

    static func dismantleNSView(_ container: ConversationContainer, coordinator: ()) {
        container.release()
    }
}

/// A kept conversation view's content: the pane, and the model, which the
/// window's own views get from their surroundings.
struct ConversationRoot: View {
    let model: AppModel
    let address: String
    let paneID: String
    let pane: PaneContext

    var body: some View {
        MessagesPane(address: address, paneID: paneID, context: pane, feed: model.feeds.feed(address))
            .environment(model)
    }
}

/// Lends a conversation's kept view a place on screen, and counts its feed
/// as shown meanwhile. From one tab's conversation to another's, SwiftUI
/// keeps this container: the conversation left stays in it, hidden, still
/// in the window. Back in a window, a view takes about as long to show as
/// one made anew.
final class ConversationContainer: NSView {
    private var shown: (address: String, feed: TranscriptFeed, feeds: MessageFeeds)?

    func show(_ next: ConversationRoot, feeds: MessageFeeds) {
        columnWidth = ChatStyle.column(next.model.prefs.fontSize) + 48
        if shown?.address != next.address {
            hideShown()
            let feed = feeds.feed(next.address)
            shown = (next.address, feed, feeds)
            feed.show()
        }
        let host: NSHostingView<ConversationRoot>
        if let kept = feeds.keptView(next.address) as? NSHostingView<ConversationRoot> {
            host = kept
            // Only when the pane changed: a new root updates the whole view.
            if kept.rootView.paneID != next.paneID || kept.rootView.pane != next.pane { kept.rootView = next }
        } else {
            host = NSHostingView(rootView: next)
            // Sized by the pane: an ideal size would measure every message.
            host.sizingOptions = []
            host.autoresizingMask = []
            feeds.keep(host, for: next.address)
        }
        if host.superview !== self { addSubview(host) }
        // A new container has no size yet: the view keeps the one it had,
        // likely the same, rather than laying out every message for none.
        if !bounds.isEmpty { fit(host) }
        host.isHidden = false
    }

    // While the pane's width changes frame after frame (a sidebar sliding
    // in or out), the conversation keeps the width it had, centered as its
    // column is, and takes the new one once the change stops. Laid out
    // again at each width, a long conversation took ~30 ms a frame, and the
    // slide showed half its frames. Only while the column fits both widths:
    // then the picture is the same, the sides being bare background. A
    // window resized or a divider dragged by hand still lays it out at
    // each step.
    private var columnWidth: CGFloat = .infinity
    private var lastWidth: CGFloat = 0
    private var lastWidthChange: CFTimeInterval = 0
    private var holding = false
    private var settle: DispatchWorkItem?

    override func layout() {
        super.layout()
        if bounds.width != lastWidth {
            let now = CACurrentMediaTime()
            // A slide starts with a small step, then comes step after step.
            let small = lastWidth > 0 && abs(bounds.width - lastWidth) < 80
            if small || now - lastWidthChange < 0.25, window?.inLiveResize == false, NSEvent.pressedMouseButtons == 0 {
                hold()
            }
            lastWidth = bounds.width
            lastWidthChange = now
        }
        // The hidden ones take the size when shown again.
        for view in subviews where !view.isHidden { fit(view) }
    }

    private func fit(_ view: NSView) {
        guard view.frame != bounds else { return }
        if holding, view.frame.height == bounds.height, min(view.frame.width, bounds.width) >= columnWidth {
            view.setFrameOrigin(NSPoint(x: ((bounds.width - view.frame.width) / 2).rounded(), y: 0))
        } else {
            view.frame = bounds
        }
    }

    /// Views keep their width until the pane's stops changing for a moment.
    private func hold() {
        holding = true
        clipsToBounds = true
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            holding = false
            clipsToBounds = false
            needsLayout = true
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// SwiftUI takes the container away: its views leave the window, and
    /// the feeds keep them a while.
    func release() {
        hideShown()
        for view in subviews { view.removeFromSuperview() }
    }

    private func hideShown() {
        guard let (address, feed, feeds) = shown else { return }
        shown = nil
        if let host = feeds.keptView(address), host.superview === self { host.isHidden = true }
        feed.hide()
    }
}
