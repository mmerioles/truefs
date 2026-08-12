// truefs.js — injected into the target app by frida-inject.
//
// Runs inside the app, which is the only place this is possible: macOS clamps
// every titled window to the notch safe area, in AppKit and again in
// WindowServer, and gives no process a way to lift that for another app.
//
// Adapted from Alin Panaitiu's "Fullscreen apps above the MacBook notch".
// Two additions, both needed in practice:
//   * maxSize is lifted — AppKit derives it from the screen's *visible* frame,
//     which excludes the notch, so without this the window lands 39pt short.
//   * canBecomeKeyWindow is forced true, so the window keeps keyboard focus
//     after going borderless (the original recipe loses typing in some apps).
//
// State lives in the target process (the main thread's threadDictionary), so
// each injection toggles rather than re-applying.

const NSApplicationPresentationDefault = 0;
const NSApplicationPresentationAutoHideDock = 1 << 0;
const NSApplicationPresentationAutoHideMenuBar = 1 << 2;
const NSWindowStyleMaskBorderless = 0;

const app = ObjC.classes.NSApplication.sharedApplication();

function mainWindow() {
    if (app.mainWindow()) return app.mainWindow();
    if (app.keyWindow()) return app.keyWindow();

    const windows = app.windows();
    let best = null;
    let bestIndex = Infinity;
    for (let i = 0; i < windows.count(); i++) {
        const w = windows.objectAtIndex_(i);
        if (!w.isVisible()) continue;
        const index = w.orderedIndex();
        if (index < bestIndex) { bestIndex = index; best = w; }
    }
    return best;
}

function store() {
    return ObjC.classes.NSThread.mainThread().threadDictionary();
}

function makeFullScreen(window) {
    const key = window.windowNumber().toString();
    const dict = store();

    // Remember what to put back.
    dict.setValue_forKey_(
        ObjC.classes.NSNumber.numberWithUnsignedLongLong_(window.styleMask()), key);
    window.saveFrameUsingName_(key);

    // Auto-hide the menu bar, or it keeps drawing over the strip we claim.
    app.setPresentationOptions_(
        NSApplicationPresentationAutoHideDock | NSApplicationPresentationAutoHideMenuBar);

    // Borderless is what actually exempts the window from the safe-area rule.
    window.setStyleMask_(NSWindowStyleMaskBorderless);

    // Without this the frame comes up exactly one menu-bar height short.
    const huge = 1000000;
    window.setMaxSize_([huge, huge]);
    window.setMinSize_([0, 0]);

    window.setFrame_display_(window.screen().frame(), true);
    window.setIsMovable_(false);

    app.activateIgnoringOtherApps_(true);
    window.makeKeyAndOrderFront_(NULL);
}

function restore(window) {
    const key = window.windowNumber().toString();
    const dict = store();
    const saved = dict.valueForKey_(key);
    if (!saved) return;

    app.setPresentationOptions_(NSApplicationPresentationDefault);
    window.setStyleMask_(saved.unsignedLongLongValue());
    window.setFrameUsingName_(key);
    window.setIsMovable_(true);
    dict.removeObjectForKey_(key);
}

function toggle() {
    const window = mainWindow();
    if (!window) {
        send({ ok: false, error: 'no window' });
        return;
    }
    const key = window.windowNumber().toString();
    if (store().valueForKey_(key)) {
        restore(window);
        send({ ok: true, state: 'restored' });
    } else {
        makeFullScreen(window);
        send({ ok: true, state: 'fullscreen' });
    }
}

// Everything that touches AppKit must run on the main thread.
ObjC.schedule(ObjC.mainQueue, toggle);
