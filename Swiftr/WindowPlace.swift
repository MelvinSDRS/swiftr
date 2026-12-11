import AppKit
import HerdrKit

/// Where the main window was, kept by Swiftr itself. At launch SwiftUI
/// opens the window on the main screen at its saved size, whichever
/// screen it was on, and saves that over AppKit's own frame
/// (`NSWindow Frame main`). So Swiftr keeps the place under a key of its
/// own as the window moves, and puts the window back there once SwiftUI
/// has placed it.
///
/// Release builds only: Debug builds share the app's settings, and a test
/// window must neither go where the person's window was nor save its own
/// place for it.
enum WindowPlace {
    static let key = "mainWindowPlace"
    /// What the last run kept, read before SwiftUI opens the window.
    private static var kept: String?
    private static var keeping = false
    private static var observers: [NSObjectProtocol] = []

    /// At the very start, before SwiftUI writes over AppKit's frame: the
    /// place Swiftr kept, or AppKit's on a first run.
    static func read() {
        #if !DEBUG
        let defaults = UserDefaults.standard
        kept = defaults.string(forKey: key) ?? defaults.string(forKey: "NSWindow Frame main")
        #endif
    }

    /// Once launched: the window back in its place on the next turn of the
    /// main queue, and again when it first takes the keyboard (SwiftUI may
    /// place it in between); from then on, its moves are kept.
    static func start() {
        #if !DEBUG
        DispatchQueue.main.async {
            if let window = NSApp.windows.first(where: AppDelegate.isMainWindow) { put(window) }
        }
        // Windows post these on the main thread.
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                guard !keeping, AppDelegate.isMainWindow(window) else { return }
                put(window)
                keep(window)
            }
        })
        // A window opened in the background never takes the keyboard: it
        // goes back in its place, and its moves are kept, all the same.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard !keeping, let window = NSApp.windows.first(where: AppDelegate.isMainWindow) else { return }
            put(window)
            keep(window)
        }
        #endif
    }

    private static func put(_ window: NSWindow) {
        guard let kept, !window.styleMask.contains(.fullScreen),
              let place = SavedWindowFrame.rect(from: kept, screens: NSScreen.screens.map(\.frame)),
              window.frame != place
        else { return }
        window.setFrame(place, display: true)
    }

    private static func keep(_ window: NSWindow) {
        keeping = true
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated { save(window) }
            })
        }
        save(window)
    }

    private static func save(_ window: NSWindow) {
        // A live resize saves once it ends; full screen and the Dock are no place.
        guard !window.inLiveResize, !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        UserDefaults.standard.set(SavedWindowFrame.text(window.frame), forKey: key)
    }
}
