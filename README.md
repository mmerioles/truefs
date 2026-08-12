# truefs

Press **⌥⌘F** to make the focused window fill the whole screen, including behind the notch.
Press again to restore it.

![app content rendering on both sides of the notch](docs/notch.png)

Menu-bar app. No permissions, no dependencies.

## Install

1. Download **truefs.dmg** from [Releases](https://github.com/mmerioles/truefs/releases)
2. Drag **truefs** to Applications
3. Open it

> macOS will say it's from an unidentified developer. Right-click in Applications,
> **Open**, **Open**. Once only.

## Use

Menu bar, **Set Up an App…**, pick an app. It restarts once.

After that, launch the app however you normally do and press **⌥⌘F**.

## Compatibility

| App | Works | Why |
|---|---|---|
| Obsidian | ✅ | |
| VS Code | ✅ | |
| iTerm | ✅ | |
| Ghostty | ✅ | |
| Spotify | ✅ | |
| Ableton Live | ✅ | |
| Slack | ✅ | |
| Notion | ✅ | |
| Cursor | ✅ | |
| Zed | ✅ | |
| **Discord** | ❌ | Signed to its developer's Apple team |
| **Google Chrome** | ❌ | Signed to its developer's Apple team |
| **Tailscale** | ❌ | Signed to its developer's Apple team |
| **Xcode** | ❌ | Signed to its developer's Apple team |
| **Safari** | ❌ | Sealed system volume |
| **Finder** | ❌ | Sealed system volume |
| **Mail** | ❌ | Sealed system volume |
| **TextEdit** | ❌ | Sealed system volume |

Apps marked ❌ can't be modified by anyone but their developer, so truefs refuses them before
touching anything. Anything not listed: try it. Setup checks the app still launches and undoes
itself if not.

## Undo

Menu bar, **Undo App Setup…** restores the originals. Do this before deleting truefs.

## Why setup is needed

macOS won't let one app move another app's window into the notch area. The only way past it is
to run code inside the app, so truefs adds a small add-on and re-signs it. The app keeps its
Hardened Runtime and its own entitlements. A backup is taken first.

## Build

```bash
./build.sh
./make-dmg.sh
```

macOS 13+.

## Troubleshooting

```bash
log stream --predicate 'subsystem == "com.truefs.app"' --level debug
```
