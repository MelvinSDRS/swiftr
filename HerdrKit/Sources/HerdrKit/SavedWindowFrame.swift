import CoreGraphics

/// A window's place as text: "x y w h", the way AppKit's own saved frame
/// (`NSWindow Frame <name>`) begins before it gives its screen's rect.
public enum SavedWindowFrame {
    /// The text kept for `frame`.
    public static func text(_ frame: CGRect) -> String {
        [frame.minX, frame.minY, frame.width, frame.height].map { String(Int($0.rounded())) }.joined(separator: " ")
    }

    /// The window's rect in `text`, Swiftr's or AppKit's, when one of
    /// `screens` (their frames) still holds at least half of it: none once
    /// that screen is gone or smaller.
    public static func rect(from text: String, screens: [CGRect]) -> CGRect? {
        let numbers = text.split(separator: " ").prefix(4).compactMap { Double($0) }
        guard numbers.count == 4, numbers[2] >= 200, numbers[3] >= 200 else { return nil }
        let rect = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        let held = screens.contains { screen in
            let part = screen.intersection(rect)
            return !part.isNull && part.width * part.height * 2 >= rect.width * rect.height
        }
        return held ? rect : nil
    }
}
