import AppKit
import HerdrKit
import IOKit.hid
import Observation

/// One hold gesture, delivered by AppKit in Swiftr and, when requested,
/// by a session event tap while another app has the keyboard.
@MainActor @Observable
final class DictationKeys {
    static let shared = DictationKeys()

    private static let systemWideDefaults = "dictationSystemWide"
    var systemWide = UserDefaults.standard.bool(forKey: systemWideDefaults) {
        didSet {
            UserDefaults.standard.set(systemWide, forKey: Self.systemWideDefaults)
            refreshAccess()
        }
    }

    // Bundle IDs survive moves and updates. Keep the display name so an
    // app can still be identified and removed after an uninstall.
    private static let exclusionsDefaults = "dictationExcludedApps"
    var excludedApps = UserDefaults.standard.dictionary(forKey: exclusionsDefaults) as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(excludedApps, forKey: Self.exclusionsDefaults) }
    }

    /// Check before consuming a shortcut, again after the hold delay,
    /// and before writing. Swiftr's own fields use the local monitor.
    var externalApplication: NSRunningApplication? {
        guard systemWide, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        if let id = app.bundleIdentifier, excludedApps[id] != nil { return nil }
        return app
    }

    enum Access { case off, needsAccessibility, needsInputMonitoring, needsPostEvent, unavailable, ready }
    private(set) var access = Access.off
    private(set) var key: DictationKey?
    @ObservationIgnored private var hold: DictationHold?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var permissionCheck: Task<Void, Never>?
    /// The key's dictation is under way, not the button's.
    @ObservationIgnored private var holding = false
    @ObservationIgnored private var generation = 0

    func install() {
        keyChanged()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            Self.shared.handle(event, outside: false) ? nil : event
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.shared.interrupt() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                Self.shared.interrupt()
                Self.shared.refreshAccess()
            }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        // Settings can be opened independently of Swiftr. A quick off/on
        // can leave a valid port with its keyboard events stripped.
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let isSettings = app?.bundleIdentifier == "com.apple.systempreferences"
                let activated = note.name == NSWorkspace.didActivateApplicationNotification
                MainActor.assumeIsolated {
                    if activated, !NSApp.isActive { Self.shared.interrupt() }
                    guard isSettings, Self.shared.systemWide else { return }
                    Self.shared.refreshAccess(rebuild: !activated)
                }
            }
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    if !NSApp.isActive { Self.shared.interrupt() }
                }
            }
        }
    }

    func keyChanged() {
        interrupt()
        key = Dictation.key
        hold = key.map { DictationHold(key: $0) }
        if key == nil { systemWide = false }
        else { refreshAccess(rebuild: true) }
    }

    /// Settings records a new key: the old one does nothing meanwhile.
    @ObservationIgnored var paused = false {
        didSet { if paused { interrupt() } }
    }

    private func interrupt() {
        generation += 1
        _ = hold?.interrupted()
        apply(.cancel, outside: false)
    }

    func openPermissionSettings() {
        let pane: String
        switch access {
        case .needsAccessibility:
            pane = "Privacy_Accessibility"
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        case .needsPostEvent:
            pane = "Privacy_Accessibility"
            _ = CGRequestPostEventAccess()
        case .needsInputMonitoring, .unavailable:
            pane = "Privacy_ListenEvent"
            if access == .needsInputMonitoring { _ = CGRequestListenEventAccess() }
        case .off, .ready:
            return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
        refreshAccess()
    }

    /// Keep watching across successive grants, revocations and failed tap
    /// creation, even if the user never switches back to Swiftr.
    private func refreshAccess(rebuild: Bool = false) {
        permissionCheck?.cancel()
        permissionCheck = nil
        guard systemWide, key != nil else {
            removeTap()
            access = .off
            return
        }
        let inSettings = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
        if rebuild { removeTap() }
        access = updateTap()
        let delay = inSettings ? 1 : (access == .ready ? 15 : 3)
        permissionCheck = Task {
            guard (try? await Task.sleep(for: .seconds(delay))) != nil else { return }
            refreshAccess()
        }
    }

    private func removeTap() {
        guard let tap else { return }
        if !NSApp.isActive { interrupt() }
        CFMachPortInvalidate(tap)
        self.tap = nil
    }

    private func updateTap() -> Access {
        guard AXIsProcessTrusted() else {
            removeTap()
            return .needsAccessibility
        }
        // Core Graphics preflight can retain its launch-time result.
        // Check the current listen permission before reusing a mixed
        // mouse/keyboard tap (mouse events alone can keep it alive).
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else {
            removeTap()
            return .needsInputMonitoring
        }
        if let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) { return .ready }
        removeTap()
        // A modifier on its own already passes through. Only a shortcut
        // that would type or run a command needs permission to intercept.
        let options: CGEventTapOptions = key?.isModifier == true ? .listenOnly : .defaultTap
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: options,
                                           eventsOfInterest: mask, callback: { _, type, event, _ in
            let swallow = MainActor.assumeIsolated { DictationKeys.shared.receive(type, event) }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: nil), let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            if options == .defaultTap, !CGPreflightPostEventAccess() { return .needsPostEvent }
            return .unavailable
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        guard CGEvent.tapIsEnabled(tap: port) else {
            removeTap()
            return .unavailable
        }
        return .ready
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if !NSApp.isActive { interrupt() }
            DispatchQueue.main.async { self.refreshAccess() }
            return false
        }
        guard !NSApp.isActive, !paused, systemWide, let hold else { return false }
        if !hold.held {
            guard type == (hold.key.isModifier ? .flagsChanged : .keyDown),
                  event.getIntegerValueField(.keyboardEventKeycode) == hold.key.code else { return false }
        }
        guard externalApplication != nil else {
            if hold.held { interrupt() }
            return false
        }
        guard let keyEvent = NSEvent(cgEvent: event) else { return false }
        return handle(keyEvent, outside: true)
    }

    private func handle(_ event: NSEvent, outside: Bool) -> Bool {
        guard !paused else { return false }
        // Esc drops a dictation, whichever way it started.
        if event.type == .keyDown, event.keyCode == 53, Dictation.shared.phase == .listening {
            interrupt()
            Dictation.shared.cancel()
            return true
        }
        guard var hold else { return false }
        if !hold.held {
            guard event.type == (hold.key.isModifier ? .flagsChanged : .keyDown), event.keyCode == hold.key.code,
                  Dictation.shared.phase == .idle, Dictation.shared.isReady else { return false }
        }
        let time = event.timestamp
        var swallow = false
        let action: DictationHold.Action
        switch event.type {
        case .flagsChanged:
            action = hold.flagsChanged(code: event.keyCode, flags: event.modifierFlags.rawValue, at: time)
        case .keyDown:
            (action, swallow) = hold.keyDown(code: event.keyCode, flags: event.modifierFlags.rawValue, isRepeat: event.isARepeat, at: time)
        case .keyUp:
            (action, swallow) = hold.keyUp(code: event.keyCode, at: time)
        default:
            action = hold.interrupted()
        }
        self.hold = hold
        guard action != .none else { return swallow }
        if outside {
            // Let a modifier used for a shortcut pass without opening the
            // microphone. Never do audio or Accessibility work in the tap.
            let wait = action == .start && hold.key.isModifier ? 0.1 : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [generation] in
                guard self.generation == generation, !NSApp.isActive else { return }
                guard self.externalApplication != nil else {
                    self.interrupt()
                    return
                }
                if action == .start, self.hold?.held != true { return }
                self.apply(action, outside: true)
            }
        } else {
            apply(action, outside: false)
        }
        return swallow
    }

    private func apply(_ action: DictationHold.Action, outside: Bool) {
        let dictation = Dictation.shared
        switch action {
        case .none:
            break
        case .start:
            guard dictation.phase == .idle, dictation.isReady else { return }
            holding = dictation.start(byKey: true, outside: outside)
        case .finish:
            guard holding else {
                dictation.sayWhyNot()
                return
            }
            holding = false
            dictation.finish()
        case .cancel:
            dictation.forgetWhyNot()
            guard holding else { return }
            holding = false
            dictation.cancel()
        }
    }
}
