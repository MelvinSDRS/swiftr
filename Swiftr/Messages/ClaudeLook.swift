import SwiftUI

/// Claude Code's own colors, from its light and dark themes: Swiftr shows
/// Claude's modes in the colors its footer gives them, and its effort in
/// Claude's orange, the color of its thinking.
nonisolated enum ClaudeLook {
    /// Claude's orange (`claude`, the same in both themes).
    static let orange = rgb(215, 119, 87)

    /// A mode's color under Claude's input box: Plan teal, Accept Edits
    /// purple, Auto amber, Bypass Permissions and Don't Ask red, Manual gray.
    static func mode(_ id: String, dark: Bool) -> Color {
        switch (id, dark) {
        case ("plan", true): rgb(72, 150, 140)
        case ("plan", false): rgb(0, 102, 102)
        case ("acceptEdits", true): rgb(175, 135, 255)
        case ("acceptEdits", false): rgb(135, 0, 255)
        case ("auto", true): rgb(255, 193, 7)
        case ("auto", false): rgb(150, 108, 30)
        case ("bypassPermissions", true), ("dontAsk", true): rgb(255, 107, 128)
        case ("bypassPermissions", false), ("dontAsk", false): rgb(171, 43, 63)
        case (_, true): rgb(153, 153, 153)
        case (_, false): rgb(102, 102, 102)
        }
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> Color {
        Color(red: r / 255, green: g / 255, blue: b / 255)
    }
}

/// Claude's orange for words: a little darker in light mode, where it would read faintly.
struct ClaudeOrangeText: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? ClaudeLook.orange : ClaudeLook.orange.mix(with: .black, by: 0.2)
    }
}

extension ShapeStyle where Self == ClaudeOrangeText {
    static var claudeOrange: ClaudeOrangeText { ClaudeOrangeText() }
}
