# truefs

Press **⌥⌘F** to make the focused window fill the whole physical display — including the area
beside and behind the notch. Press again to restore it.

Menu-bar app. No Dock icon, no dependencies.

## Install

```bash
git clone git@github.com:mmerioles/truefs.git
cd truefs
./install.sh
```

That builds it, installs to `/Applications`, and launches it. It runs in the menu bar.

**It asks for no permissions.** See below.

## Use

Prepare an app once, then always launch it with `truefs-launch.sh`:

```bash
./truefs-prepare.sh "Obsidian"
./truefs-launch.sh  "Obsidian"
```

Focus its window and press **⌥⌘F**.

## Permissions

truefs needs **no permissions** to do its job. True fullscreen works by sending a notification
to code running inside the prepared app, which then resizes its own window. No Accessibility, no
Screen Recording, no Input Monitoring. The ⌥⌘F shortcut uses a Carbon hotkey, which needs no
permission either.

There is one optional extra:

**Fallback Mode** (menu bar, off by default) lets truefs also resize apps you have *not*
prepared — Safari, Finder, and anything else that cannot be prepared. That uses the
Accessibility API, so macOS asks for "control your computer" access. It is worth knowing that
this mode **cannot reach the notch** — macOS clamps those windows below the safe area. It only
gets you full width and full height under the Dock.

If you only want what truefs is for, leave it off and grant nothing.

## Uninstall

```bash
./uninstall.sh
```

Removes the app, clears any permission, and offers to restore apps you prepared.

## What preparing an app does

macOS clamps every titled window to the safe area, in AppKit *and* in WindowServer. No app can
lift that for another app's window. The only way past it is to run code inside the target app,
so `truefs-prepare.sh` re-signs the app without the Hardened Runtime and `truefs-launch.sh`
starts it with a small payload loaded.

Before you prepare an app:

- It gets **re-signed**, replacing the vendor signature. iCloud, App Groups, DRM and shared
  keychain access may break. App Store and sandboxed apps often break outright.
- App updates revert it — re-run `prepare`.
- It must be started with `truefs-launch.sh`.
- **Safari, Finder, Mail and TextEdit can never be prepared** (sealed system volume).
- The original is backed up to `~/.truefs/backups`. Undo with:
  `./truefs-prepare.sh --restore "Obsidian"`

Good first candidates: Obsidian, VS Code.

## Menu

| | |
|---|---|
| Toggle truefs | ⌥⌘F |
| Restore All Windows | |
| Fallback Mode | optional, needs Accessibility |
| Launch at Login | |
| Quit | restores windows first |

## Requirements

macOS 13+. SIP can stay on.

## Troubleshooting

```bash
log stream --predicate 'subsystem == "com.truefs.app"' --level debug
```

Nothing happens on ⌥⌘F — the app is not prepared. Run `truefs-prepare.sh`, then start it with
`truefs-launch.sh`.

## Build without installing

```bash
./build.sh        # -> build/truefs.app
./make-dmg.sh     # -> build/truefs.dmg
```

## Layout

```
truefs/
├── truefsApp.swift            entry point
├── AppDelegate.swift          menu bar, lifecycle
├── HotKeyManager.swift        global ⌥⌘F
├── InjectionBridge.swift      talks to prepared apps
├── WindowManager.swift        toggle, enter, restore
├── AccessibilityManager.swift fallback mode only
├── ScreenManager.swift        display lookup
├── WindowStateStore.swift     saved frames, per window
├── PermissionOnboarding.swift setup window, fallback mode only
└── Logging.swift

inject/truefs-inject.m         runs inside prepared apps
```
