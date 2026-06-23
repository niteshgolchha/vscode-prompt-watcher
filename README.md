# PromptWatcher

A macOS menu bar utility that watches VS Code windows for interactive
yes/no-style prompts (e.g. "Do you want to proceed? 1. Yes 2. No") and
automatically types `1` to keep things moving.

## How it works

- Polls the macOS Accessibility tree of every running VS Code window
  (no screenshots/OCR).
- Only acts when the visible text matches a numbered-choice pattern
  (`1. ...` / `2. ...`) **and** contains a nearby keyword such as
  "do you want", "allow", "proceed", "yes/no" — this avoids false
  positives from ordinary numbered lists in code or markdown.
- On a match it raises/focuses the window, simulates a `1` key press,
  and logs the action (with a text snippet) to
  `~/Library/Logs/PromptWatcher.log`.
- Dedupes per window so it won't repeatedly press `1` while the same
  prompt text stays on screen.

## Build

```sh
./build.sh
```

This compiles the Swift package and copies the binary into
`PromptWatcher.app/Contents/MacOS/`.

## Run

```sh
open PromptWatcher.app
```

The app has no Dock icon — look for its icon in the menu bar. Click
it to:

- **Start Watching** / **Stop Watching** — toggle scanning (polls
  every 1.5s while active).
- **Open Log** — view recent detections/actions.
- **Quit** — stop the app entirely.

The first time you start watching, macOS will prompt you to grant
**Accessibility** access (System Settings → Privacy & Security →
Accessibility) — required to read VS Code's window text.

## Caveats

This is a heuristic text match, not a guarantee. If VS Code's
accessibility tree renders differently than expected, or a prompt
doesn't use a "1. / 2." style, detection may miss it. Conversely, a
contrived numbered list plus keyword combination in an editor could
in theory false-trigger a keystroke. Check the log periodically
before trusting it unattended for long stretches.
