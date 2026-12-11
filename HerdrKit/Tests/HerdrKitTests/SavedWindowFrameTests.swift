import CoreGraphics
import Testing
@testable import HerdrKit

/// The main window's place, kept between runs.
@Suite struct SavedWindowFrameTests {
    // Two screens side by side, the second one to the right.
    private let screens = [CGRect(x: 0, y: 0, width: 2304, height: 1296), CGRect(x: 2304, y: 0, width: 2304, height: 1296)]

    @Test func readsItsOwnText() {
        let frame = CGRect(x: 2304, y: 0, width: 2304, height: 1266)
        #expect(SavedWindowFrame.text(frame) == "2304 0 2304 1266")
        #expect(SavedWindowFrame.rect(from: SavedWindowFrame.text(frame), screens: screens) == frame)
    }

    @Test func readsAppKitsFrameWithItsScreenAndTile() {
        let saved = #"2304 0 2304 1266 2304 0 2304 1266 {"tilingState":{"tilingPosition":9,"normalizedSize":1}}"#
        #expect(SavedWindowFrame.rect(from: saved, screens: screens) == CGRect(x: 2304, y: 0, width: 2304, height: 1266))
    }

    @Test func keepsAWindowMostlyOnAScreen() {
        // 60 points over the left screen's edge.
        #expect(SavedWindowFrame.rect(from: "2244 0 2304 1266", screens: screens) != nil)
    }

    @Test func dropsAPlaceNoScreenHolds() {
        // The second screen unplugged.
        #expect(SavedWindowFrame.rect(from: "2304 0 2304 1266", screens: [screens[0]]) == nil)
        // Mostly off every screen.
        #expect(SavedWindowFrame.rect(from: "4000 900 1300 820", screens: screens) == nil)
    }

    @Test func dropsWhatIsNotAPlace() {
        #expect(SavedWindowFrame.rect(from: "", screens: screens) == nil)
        #expect(SavedWindowFrame.rect(from: "2304 0 abc 1266", screens: screens) == nil)
        #expect(SavedWindowFrame.rect(from: "0 0 50 40", screens: screens) == nil)
    }
}
