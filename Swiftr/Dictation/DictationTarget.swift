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
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier,
              let field = Self.focused(in: pid) else { return nil }
        self.pid = pid
        self.field = field
        selection = Self.selectedRange(of: field)
    }

    private var stillFocused: Bool {
        guard DictationKeys.shared.systemWide, AXIsProcessTrusted(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let current = Self.focused(in: pid), CFEqual(field, current) else { return false }
        guard let selection else { return true }
        guard let now = Self.selectedRange(of: current) else { return false }
        return now.location == selection.location && now.length == selection.length
    }

    func insert(_ text: String) async -> Bool {
        guard stillFocused else { return false }
        let piece = selection.map {
            DictationText.insertion(text, before: neighbor(at: $0.location - 1),
                                    after: neighbor(at: $0.location + $0.length))
        } ?? text
        var writable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
           writable.boolValue {
            guard stillFocused else { return false }
            return AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, piece as CFString) == .success
        }

        // Some editors only allow text input through the keyboard. Only
        // address an identifiable text control, never a generic app window.
        guard let selection, let role = Self.attribute(kAXRoleAttribute, of: field) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              piece.rangeOfCharacter(from: .controlCharacters) == nil, stillFocused else { return false }
        for chunk in DictationText.keyEvents(for: piece) {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { return false }
            for event in [down, up] {
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                event.postToPid(pid)
            }
        }
        // Posting is asynchronous. Offer Copy if the editor ignored input.
        try? await Task.sleep(for: .milliseconds(150))
        guard let now = Self.selectedRange(of: field) else { return false }
        return now.length == 0 && now.location - selection.location == piece.utf16.count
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
