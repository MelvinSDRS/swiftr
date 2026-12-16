import AppKit
import HerdrKit

/// A field in another app. Keep its identity and selection, never its
/// contents. AXSelectedText replaces the selection without using the
/// clipboard, sending a Return key, or activating either app.
struct DictationTarget {
    private let field: AXUIElement
    private let pid: pid_t
    private let selection: CFRange?

    init?() {
        guard let pid = DictationKeys.shared.externalApplication?.processIdentifier,
              let field = Self.focused(in: pid) else { return nil }
        self.pid = pid
        self.field = field
        selection = Self.selectedRange(of: field)
    }

    private func stillFocused(at offset: Int = 0) -> Bool {
        guard AXIsProcessTrusted(),
              DictationKeys.shared.externalApplication?.processIdentifier == pid,
              let current = Self.focused(in: pid), CFEqual(field, current) else { return false }
        guard let selection else { return true }
        guard let now = Self.selectedRange(of: current) else { return false }
        return now.location - selection.location == offset && now.length == (offset == 0 ? selection.length : 0)
    }

    func insert(_ text: String) async -> Bool {
        guard stillFocused() else { return false }
        let piece = selection.map {
            DictationText.insertion(text, before: neighbor(at: $0.location - 1),
                                    after: neighbor(at: $0.location + $0.length))
        } ?? text
        // Chromium (including Electron) reports a successful AXSelectedText
        // write even when its web editor stays empty. Choose one input
        // method up front so a delayed AX write can never double the text.
        let chromium = Self.attribute("ChromeAXNodeId", of: field) != nil
        var writable = DarwinBoolean(false)
        if !chromium,
           AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
           writable.boolValue {
            guard stillFocused() else { return false }
            return AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, piece as CFString) == .success
        }

        // Some editors only allow text input through the keyboard. Only
        // address an identifiable text control, never a generic app window.
        guard let selection, let role = Self.attribute(kAXRoleAttribute, of: field) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              piece.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let chunks = DictationText.keyEvents(for: piece, singleUnit: chromium)
        guard !chunks.isEmpty else { return false }
        // Bound the number of in-flight keystrokes. Recheck the target
        // and caret before continuing a long dictation.
        let batchSize = 64
        var sent = 0
        for start in stride(from: 0, to: chunks.count, by: batchSize) {
            guard stillFocused(at: sent) else { return false }
            for chunk in chunks[start...].prefix(batchSize) {
                guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return false }
                for event in [down, up] {
                    event.flags = []
                    event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                    event.postToPid(pid)
                }
                sent += chunk.count
            }
            guard await confirmedInsertion(from: selection.location, count: sent) else { return false }
        }
        return true
    }

    /// Posting and the editor's accessibility updates are asynchronous.
    /// If the caret never catches up, offer Copy without retrying.
    private func confirmedInsertion(from start: Int, count: Int) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return false }
            if let now = Self.selectedRange(of: field), now.length == 0, now.location - start == count { return true }
        } while ContinuousClock.now < deadline
        return false
    }

    private static func focused(in pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let value = attribute(kAXFocusedUIElementAttribute, of: app),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let field = value as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.2)
        guard attribute(kAXSubroleAttribute, of: field) as? String != kAXSecureTextFieldSubrole else { return nil }
        return field
    }

    private static func selectedRange(of field: AXUIElement) -> CFRange? {
        var range = CFRange()
        guard let value = attribute(kAXSelectedTextRangeAttribute, of: field),
              CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0, range.location <= Int.max - range.length else { return nil }
        return range
    }

    /// Ask for one character on either side, only when writing. Some
    /// editors support insertion but don't expose surrounding text.
    private func neighbor(at index: Int) -> Character? {
        var range = CFRange(location: index, length: 1)
        var value: CFTypeRef?
        guard index >= 0, let parameter = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                         parameter, &value) == .success else { return nil }
        return (value as? String)?.first
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
