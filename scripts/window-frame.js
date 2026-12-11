// Where the window of process `pid` is now, written as AppKit saves a
// window's frame ("x y w h" of the window, then of its screen's visible
// part): install.sh keeps Swiftr's window there across the reinstall.
// Prints nothing when the process shows no window.
//     osascript -l JavaScript window-frame.js <pid>
ObjC.import("AppKit")
ObjC.import("CoreGraphics")

function run(argv) {
    // Without an app, screens other than the main one have no menu bar,
    // so their visible part would not match what Swiftr saves.
    $.NSApplication.sharedApplication
    const pid = parseInt(argv[0])
    const list = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, 0)))
    // The largest window: the main one, not Settings.
    let best = null
    for (const w of list) {
        if (w.kCGWindowOwnerPID !== pid || w.kCGWindowLayer !== 0) continue
        const b = w.kCGWindowBounds
        if (!best || b.Width * b.Height > best.Width * best.Height) best = b
    }
    if (!best) return ""
    // Window bounds count from the main screen's top left, AppKit's frames
    // from its bottom left.
    const screens = $.NSScreen.screens
    const top = screens.objectAtIndex(0).frame.size.height
    const x = best.X, w = best.Width, h = best.Height, y = top - best.Y - h
    const cx = x + w / 2, cy = y + h / 2
    for (let i = 0; i < screens.count; i++) {
        const s = screens.objectAtIndex(i), f = s.frame
        if (cx < f.origin.x || cx >= f.origin.x + f.size.width || cy < f.origin.y || cy >= f.origin.y + f.size.height) continue
        const v = s.visibleFrame
        return [x, y, w, h, v.origin.x, v.origin.y, v.size.width, v.size.height].map(Math.round).join(" ") + " "
    }
    return ""
}
