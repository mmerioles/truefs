# truefs

Press **⌥⌘F** to make the focused window fill the whole screen — including behind the notch.
Press again to restore it.

Menu-bar app. No permissions, no dependencies.

## Install

```bash
git clone git@github.com:mmerioles/truefs.git
cd truefs
./install.sh
```

## Use

Set up an app once, then always start it with `truefs-launch.sh`:

```bash
./truefs-prepare.sh "Obsidian"
./truefs-launch.sh  "Obsidian"
```

Focus its window, press **⌥⌘F**.

## Uninstall

```bash
./uninstall.sh
```

## Why apps need setting up

macOS won't let any app put another app's window into the notch area. The only way around it is
to run code inside the app itself, so `truefs-prepare.sh` re-signs it and `truefs-launch.sh`
starts it with a small payload loaded.

This replaces the app's signature, so iCloud, DRM and shared keychain access may break, and app
updates undo it. The original is backed up — undo with:

```bash
./truefs-prepare.sh --restore "Obsidian"
```

Safari, Finder, Mail and TextEdit can't be set up at all. For those, turn on **Fallback Mode**
in the menu: it resizes them with the Accessibility permission, but can't reach the notch.

## Troubleshooting

```bash
log stream --predicate 'subsystem == "com.truefs.app"' --level debug
```

Requires macOS 13+.
