# truefs

Press **⌥⌘F** to make the focused window fill the whole screen — including behind the notch.
Press again to restore it.

Menu-bar app. No permissions, no dependencies.

## Install

1. Download **truefs.dmg** from [Releases](https://github.com/mmerioles/truefs/releases)
2. Drag **truefs** to Applications
3. Open it

> macOS will say it's from an unidentified developer. Right-click in Applications →
> **Open** → **Open**. Once only.

## Use

Menu bar → **Set Up an App…** → pick an app. It restarts once.

From then on, launch that app however you normally do and press **⌥⌘F**.

## Apps that can't be set up

truefs refuses these before touching anything, and tells you why:

- **Discord, Slack, Chrome** — signed with entitlements tied to their developer's Apple team.
  Only that developer can sign them.
- **Safari, Finder, Mail, TextEdit** — on the sealed system volume.

Works on Obsidian, VS Code, iTerm, Spotify, and most other apps.

## Undo

Menu bar → **Undo App Setup…** restores the originals. Do this before deleting truefs.

## Why setup is needed

macOS won't let one app move another app's window into the notch area — it's blocked in AppKit
and again in WindowServer. The only way past it is to run code inside the app itself, so truefs
adds a small add-on and re-signs it.

The app keeps its Hardened Runtime and its own entitlements; truefs only adds the two that
permit loading the add-on. A full backup is taken first, and setup test-launches the app — if it
doesn't start, the original is put back automatically.

## Build

```bash
./build.sh        # -> build/truefs.app
./make-dmg.sh     # -> build/truefs.dmg
```

macOS 13+.

## Troubleshooting

```bash
log stream --predicate 'subsystem == "com.truefs.app"' --level debug
```
