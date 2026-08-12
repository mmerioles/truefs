//
//  truefs-inject.m
//  truefs — injected payload
//
//  This code does NOT run inside truefs. It is loaded into the *target*
//  application via DYLD_INSERT_LIBRARIES, and everything it does happens in
//  that app's own process.
//
//  That is the whole point. macOS lets an application do whatever it likes to
//  its own windows, but gives another process no way to do the same from the
//  outside: AppKit's -[NSWindow constrainFrameRect:toScreen:] clamps every
//  titled window to the screen's safe area, inside the owning process, before
//  WindowServer ever sees the frame. Accessibility writes are clamped by it,
//  and so is native fullscreen. Running here is the only way past it.
//
//  Compared with the well-known Frida recipe for this, which sets
//  styleMask = NSWindowStyleMaskBorderless, this swizzles the constraining
//  method itself. Borderless works, but it makes the window unable to become
//  key (keyboard input dies) and crashes some apps outright. Neutralising
//  constrainFrameRect: is both narrower and safer: the window keeps its class,
//  its responder chain and its focus behaviour, and simply stops being clamped.
//
//  Protocol: truefs posts a distributed notification. We answer only if it
//  is addressed to our PID.
//

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

static NSString *const kToggleNotification = @"com.truefs.toggle";
static NSString *const kRestoreNotification = @"com.truefs.restore";
/// Sent back so truefs knows this app is injected and must NOT also get
/// the Accessibility fallback applied to it.
static NSString *const kAckNotification = @"com.truefs.ack";

/// Windows this payload currently holds in truefs mode:
/// @(windowNumber) -> @{ @"frame", @"mask", @"options" }
static NSMutableDictionary *gManaged;

/// Set only while we are applying a frame we do not want clamped.
static BOOL gBypassConstrain = NO;

#pragma mark - The swizzle

@implementation NSWindow (truefs)

- (NSRect)truefs_constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen *)screen {
    if (gBypassConstrain) {
        // Hand back exactly what was asked for: no safe-area clamp, no
        // menu-bar avoidance. This is the line that makes the notch reachable.
        return frameRect;
    }
    return [self truefs_constrainFrameRect:frameRect toScreen:screen];
}

// A borderless window returns NO from these by default, which is why the
// well-known Frida recipe kills keyboard input: the window can no longer
// become key or main. Forcing YES for windows we manage keeps typing,
// menus and the responder chain working while borderless.

- (BOOL)truefs_canBecomeKeyWindow {
    if (gManaged[@(self.windowNumber)]) return YES;
    return [self truefs_canBecomeKeyWindow];
}

- (BOOL)truefs_canBecomeMainWindow {
    if (gManaged[@(self.windowNumber)]) return YES;
    return [self truefs_canBecomeMainWindow];
}

@end

static void SwapMethods(Class cls, SEL original, SEL replacement) {
    Method a = class_getInstanceMethod(cls, original);
    Method b = class_getInstanceMethod(cls, replacement);
    if (a && b) method_exchangeImplementations(a, b);
}

static void InstallSwizzle(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = [NSWindow class];
        SwapMethods(cls, @selector(constrainFrameRect:toScreen:),
                         @selector(truefs_constrainFrameRect:toScreen:));
        SwapMethods(cls, @selector(canBecomeKeyWindow),
                         @selector(truefs_canBecomeKeyWindow));
        SwapMethods(cls, @selector(canBecomeMainWindow),
                         @selector(truefs_canBecomeMainWindow));
    });
}

#pragma mark - Window selection

/// The window the user means: main, else key, else the frontmost visible one.
static NSWindow *truefsTargetWindow(void) {
    NSApplication *app = NSApp;
    if (!app) return nil;

    NSWindow *window = app.mainWindow ?: app.keyWindow;
    if (window) return window;

    for (NSWindow *candidate in app.windows) {
        if (candidate.isVisible && candidate.screen != nil) return candidate;
    }
    return nil;
}

#pragma mark - Enter / exit

static void EnterFullScreen(NSWindow *window) {
    NSScreen *screen = window.screen ?: NSScreen.mainScreen;
    if (!screen) return;

    NSNumber *key = @(window.windowNumber);

    gManaged[key] = @{
        @"frame": [NSValue valueWithRect:window.frame],
        @"mask": @(window.styleMask),
        @"options": @(NSApp.presentationOptions),
        @"maxSize": [NSValue valueWithSize:window.maxSize],
        @"minSize": [NSValue valueWithSize:window.minSize],
        @"behavior": @(window.collectionBehavior),
    };

    // Auto-hide the menu bar and Dock. Without this the menu bar keeps drawing
    // on top of the strip we just claimed, so the notch area would show the
    // menu bar rather than the app. This applies while this app is frontmost,
    // which is exactly the right scope — no global system setting is touched.
    @try {
        NSApp.presentationOptions = NSApplicationPresentationAutoHideMenuBar
                                  | NSApplicationPresentationAutoHideDock;
    } @catch (NSException *e) {
        // Some apps already hold conflicting presentation options.
        NSLog(@"[truefs] presentationOptions rejected: %@", e.reason);
    }

    // Going borderless is what actually unlocks the notch strip. Defeating
    // constrainFrameRect: only stops AppKit clamping the frame in-process;
    // measurement shows WindowServer *also* holds titled windows below the
    // safe area, reporting Y=38 H=1131 no matter what AppKit believes. A
    // borderless window is exempt from that server-side rule.
    window.styleMask = NSWindowStyleMaskBorderless;

    // Defeating the constraints still leaves the frame 39pt short: a resizable
    // window carries a maxSize AppKit derives from the screen's *visible*
    // frame, which excludes the notch strip. Lift it for the duration.
    window.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    window.minSize = NSMakeSize(0, 0);

    gBypassConstrain = YES;
    [window setFrame:screen.frame display:YES];
    gBypassConstrain = NO;

    // Borderless windows lose key status; take it back explicitly (the
    // canBecomeKeyWindow swizzle above is what allows this to succeed).
    // Activating also matters for correctness, not just focus:
    // presentationOptions are only honoured for the *active* app, so without
    // this the menu bar would keep drawing over the strip we just claimed.
    [NSApp activateIgnoringOtherApps:YES];
    [window makeKeyAndOrderFront:nil];

    NSLog(@"[truefs] fullscreen -> %@ (screen %@)",
          NSStringFromRect(window.frame), NSStringFromRect(screen.frame));
}

static void ExitFullScreen(NSWindow *window) {
    NSNumber *key = @(window.windowNumber);
    NSDictionary *saved = gManaged[key];
    if (!saved) return;

    @try {
        NSApp.presentationOptions = [saved[@"options"] unsignedIntegerValue];
    } @catch (NSException *e) {
        NSApp.presentationOptions = NSApplicationPresentationDefault;
    }

    window.styleMask = [saved[@"mask"] unsignedIntegerValue];
    window.titlebarAppearsTransparent = NO;
    window.titleVisibility = NSWindowTitleVisible;
    window.maxSize = [saved[@"maxSize"] sizeValue];
    window.minSize = [saved[@"minSize"] sizeValue];

    // Going borderless tears down the title bar, and putting the style mask
    // back does not reliably bring the close/minimise/zoom buttons with it —
    // the window ends up with no way to close it. Unhide them explicitly.
    NSWindowButton buttons[] = {
        NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton,
    };
    for (int i = 0; i < 3; i++) {
        NSButton *button = [window standardWindowButton:buttons[i]];
        if (button) {
            button.hidden = NO;
            button.alphaValue = 1.0;
        }
    }

    NSRect target = [saved[@"frame"] rectValue];

    // If the saved frame is no longer on any display (screen arrangement
    // changed, or the window drifted onto another Space), it would come back
    // invisible. Centre it on the main screen instead of losing it.
    BOOL visibleSomewhere = NO;
    for (NSScreen *screen in NSScreen.screens) {
        if (NSIntersectsRect(target, screen.frame)) { visibleSomewhere = YES; break; }
    }
    if (!visibleSomewhere) {
        NSRect bounds = NSScreen.mainScreen.visibleFrame;
        target.origin.x = NSMidX(bounds) - target.size.width / 2;
        target.origin.y = NSMidY(bounds) - target.size.height / 2;
        NSLog(@"[truefs] saved frame was off-screen; re-centring");
    }

    gBypassConstrain = YES;
    [window setFrame:target display:YES];
    gBypassConstrain = NO;

    // Make sure the window actually comes back to the user. Going borderless
    // and back can leave the app hidden or the window parked on another Space,
    // which looks exactly like it vanished.
    window.collectionBehavior |= NSWindowCollectionBehaviorMoveToActiveSpace;
    [NSApp unhide:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [window deminiaturize:nil];
    [window makeKeyAndOrderFront:nil];

    [gManaged removeObjectForKey:key];
    NSLog(@"[truefs] restored -> %@", NSStringFromRect(window.frame));
}

static void ToggleFullScreen(void) {
    NSWindow *window = truefsTargetWindow();
    if (!window) {
        NSLog(@"[truefs] no target window in this app");
        return;
    }
    if (gManaged[@(window.windowNumber)]) {
        ExitFullScreen(window);
    } else {
        EnterFullScreen(window);
    }
}

static void RestoreAll(void) {
    for (NSNumber *key in gManaged.allKeys) {
        for (NSWindow *window in NSApp.windows) {
            if (window.windowNumber == key.integerValue) {
                ExitFullScreen(window);
                break;
            }
        }
    }
}

#pragma mark - Entry point

/// Runs automatically when the dylib is loaded into the target app.
__attribute__((constructor))
static void truefsInjectInit(void) {
    gManaged = [NSMutableDictionary new];
    InstallSwizzle();

    NSDistributedNotificationCenter *center =
        [NSDistributedNotificationCenter defaultCenter];

    // A notification with no pid is broadcast to every injected app; one with
    // a pid is addressed to a single app. truefs always sends the pid so
    // only the frontmost app reacts.
    void (^handler)(NSNotification *) = ^(NSNotification *note) {
        NSString *pid = note.userInfo[@"pid"];
        if (pid && pid.intValue != getpid()) return;

        // Acknowledge immediately, before doing the work: truefs waits only
        // a few milliseconds to decide whether to use its fallback path.
        [[NSDistributedNotificationCenter defaultCenter]
            postNotificationName:kAckNotification
                          object:nil
                        userInfo:@{@"pid": [@(getpid()) stringValue]}
              deliverImmediately:YES];

        if ([note.name isEqualToString:kRestoreNotification]) {
            RestoreAll();
        } else {
            ToggleFullScreen();
        }
    };

    [center addObserverForName:kToggleNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:handler];

    [center addObserverForName:kRestoreNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:handler];

    NSLog(@"[truefs] injected into pid %d (%@)",
          getpid(), NSProcessInfo.processInfo.processName);
}
