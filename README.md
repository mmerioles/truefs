# truefs

Press **⌥⌘F** to make the focused window fill the whole screen — including behind the notch.
Press again to restore it.

Works in **any** app. Nothing on disk is modified.

## ⚠️ Requires SIP disabled

macOS does not let one app resize another app's window into the notch area. The only way past
it is to run code inside the target app, and macOS blocks that for any app with the Hardened
Runtime — which is every app worth using — unless System Integrity Protection is off.

**This meaningfully weakens your Mac's security.** Decide accordingly.

<details>
<summary>How to disable SIP</summary>

1. Shut down
2. Hold the power button until "Loading startup options"
3. **Options → Continue → Utilities → Terminal**
4. Run `csrutil disable`, confirm, then reboot

Re-enable any time with `csrutil enable` from the same place.
</details>

## Install

1. Download **truefs.dmg** from [Releases](https://github.com/mmerioles/truefs/releases)
2. Drag **truefs** to Applications
3. Open it, then menu bar → **Enable Passwordless Toggle** (one admin prompt)

Then press **⌥⌘F** in any app.

> macOS will say truefs is from an unidentified developer. Right-click it in Applications →
> **Open** → **Open**. Only needed once.

## How it works

`frida-inject` attaches to the frontmost app and runs [`truefs.js`](truefs.js) inside it, which
makes the window borderless, auto-hides the menu bar, and sets the frame to the full display.
Only the app itself can do this, which is why the code has to run in there.

Injection needs root, so truefs adds a sudoers rule scoped to its own `frida-inject` helper —
not a blanket NOPASSWD.

Based on [Alin Panaitiu's write-up](https://notes.alinpanaitiu.com/Fullscreen%20apps%20above%20the%20MacBook%20notch),
with two fixes: `maxSize` is lifted (AppKit derives it from the screen's *visible* frame, so
without it the window lands 39pt short) and the window is forced to stay key (borderless windows
otherwise lose keyboard focus).

## Build from source

```bash
./build.sh        # -> build/truefs.app  (downloads frida-inject on first run)
./make-dmg.sh     # -> build/truefs.dmg
```

Requires macOS 13+.

## Troubleshooting

```bash
log stream --predicate 'subsystem == "com.truefs.app"' --level debug
```

⌥⌘F does nothing — check SIP is actually off (`csrutil status`) and that Passwordless Toggle is
enabled in the menu.
