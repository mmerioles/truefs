# truefs

Press **⌥⌘F** to make the focused window fill the whole screen — including behind the notch.
Press again to restore it.

Menu-bar app. No permissions, no dependencies.

## Install

1. Download **truefs.dmg** from [Releases](https://github.com/mmerioles/truefs/releases)
2. Drag **truefs** to Applications
3. Open it

It lives in the menu bar. First launch offers to set up your first app.

> macOS will say truefs is from an unidentified developer. Right-click it in Applications →
> **Open** → **Open**. Only needed once.

## Use

Menu bar → **Set Up an App…** → pick an app. It restarts once.

After that, launch that app however you normally do and press **⌥⌘F**. The setup is permanent.

## Apps that can't be set up

Safari, Finder, Mail and TextEdit are on a sealed system volume and can't be modified. Chrome
refuses to be re-signed. For these, turn on **Fallback Mode** in the menu — it resizes them
using the Accessibility permission, but can't reach the notch.

Everything else works: Obsidian, VS Code, Ghostty, iTerm, Slack, Notion, and so on.

## Undo

Menu bar → **Undo App Setup…** restores the original versions of every app you set up.
Do this before deleting truefs.

## Why setup is needed

macOS won't let any app move another app's window into the notch area — it's blocked in AppKit
and again in WindowServer. The only way around it is to run code inside the app itself, so
truefs adds a small payload to it and re-signs it. That replaces the app's signature, so iCloud,
DRM and shared keychain access may break, and app updates undo it. The original is always backed
up first.

## Build from source

```bash
./build.sh        # -> build/truefs.app
./make-dmg.sh     # -> build/truefs.dmg
```

Requires macOS 13+.

## Troubleshooting

```bash
log stream --predicate 'subsystem == "com.truefs.app"' --level debug
```
