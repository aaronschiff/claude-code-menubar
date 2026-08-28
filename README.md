# claude-code-menubar

A macOS menubar indicator for [Claude Code](https://claude.com/claude-code) sessions, built on [Hammerspoon](https://www.hammerspoon.org/).

It draws the Claude Code mascot in your menubar, tinted to the most urgent state across all your running sessions, so you can tell whether Claude needs you without switching windows or waiting for a notification:

| Color | Status | Meaning |
|---|---|---|
| White | working | Claude is doing something |
| Green | ready | Turn finished, waiting on your next message |
| Amber | needs you | Blocked on a permission prompt or a question |
| Grey | idle | No Claude Code sessions running |

If several sessions share the top state, a count is appended to the icon. Click it to see every live session — labelled with its conversation title, project directory, state, and how long it's been in that state — and click any entry to bring that session's terminal to the front and switch to its tab.

## How it works

Claude Code already maintains a small JSON file per session at `~/.claude/sessions/<pid>.json`, containing its `status` (`busy` / `idle` / `waiting`), name, working directory, and last-update time. This tool just reads that — **no Claude Code hooks, plugins, or config changes are required.** Sessions that were already running before Hammerspoon loaded show up immediately, and an `hs.pathwatcher` on the sessions directory keeps the icon updated essentially instantly (a 3-second timer is only a backstop for sessions that die without cleaning up their file).

Only interactive CLI sessions are shown — headless `claude -p` runs and the Claude desktop app are filtered out.

Clicking a session to focus its terminal tab works by matching the session's conversation title (recorded in its transcript) against the terminal's tab labels via the accessibility API, then raising that window and selecting the tab. This isn't specific to any one terminal app — it walks up the process tree from the session's PID to find whichever GUI app owns it.

## Requirements

- macOS
- [Hammerspoon](https://www.hammerspoon.org/) installed and running
- Claude Code CLI (the indicator reads its session files; no particular version is required, but it depends on the `~/.claude/sessions/<pid>.json` format, which is an internal implementation detail of Claude Code and could change in future versions)

## Installation

1. Clone this repo somewhere on your Mac, e.g.:

   ```sh
   git clone https://github.com/aaronschiff/claude-code-menubar.git ~/.hammerspoon/claude-code-menubar
   ```

   (Any location works — you just need to point `init.lua` at it in the next step. Putting it directly under `~/.hammerspoon/` is simplest.)

2. Add these lines to your `~/.hammerspoon/init.lua`:

   ```lua
   package.path = package.path .. ";" .. os.getenv("HOME") .. "/.hammerspoon/claude-code-menubar/?.lua"
   require("hs.ipc")  -- optional, but needed for the `hs -c` troubleshooting commands below
   require("claude-menubar").start()
   ```

   Adjust the path in the first line if you cloned the repo somewhere other than `~/.hammerspoon/claude-code-menubar`.

3. Reload your Hammerspoon config (Hammerspoon menu → Reload Config, or `hs -c "hs.reload()"` from a fresh terminal — see the note below on why you can't reload from inside a running `hs -c` session).

4. The Claude Code mascot should appear in your menubar. If you don't see it and you have a notched Mac, your menubar may be too full — see [Troubleshooting](#troubleshooting).

## Usage

- **Hover/glance**: icon color tells you the most urgent state across all sessions.
- **Click**: opens a dropdown listing every live session, sorted most-urgent-first, each showing its conversation title, project, state, and elapsed time.
- **Click a session**: brings its terminal to the front and switches to that session's tab (if the terminal exposes tabs via the accessibility API and the tab can still be identified — very new sessions that haven't been given a conversation title yet just activate the terminal without selecting a tab).
- **"Reload indicator"**: at the bottom of the dropdown, reloads the whole Hammerspoon config.

## Troubleshooting

From a terminal, with `hs.ipc` loaded (see step 2 above):

```sh
# Dump current state: is the icon in the menubar, what's it showing, what sessions exist
hs -c 'print(require("claude-menubar").status())'

# Preview the dropdown contents as plain text, without clicking
hs -c 'print(require("claude-menubar").menu_preview())'

# Exercise the focus/tab-selection logic for a specific session, by PID
hs -c 'print(require("claude-menubar").focus(1234))'

# Render each state's icon to a PNG so you can eyeball it
hs -c 'print(require("claude-menubar").dump_icons("/tmp"))'
```

**Icon not visible?** On a notched MacBook, menubar items that don't fit are pushed behind the notch and silently render nothing — while still reporting themselves as present. Free up menubar space (remove or hide other menubar icons) rather than assuming the indicator has failed. You can confirm it's actually running with the `status()` call above even when you can't see it.

**Don't reload with `hs -c "hs.reload()"`.** In practice this hangs, because reloading tears down the very IPC channel the command is using to talk to Hammerspoon. Use the Hammerspoon menu's "Reload Config", a keyboard shortcut bound to `hs.reload()`, or the "Reload indicator" item in this tool's own dropdown.

## Known limitations

- macOS + Hammerspoon only.
- Depends on the internal format of `~/.claude/sessions/<pid>.json`, which Claude Code doesn't document as a stable public interface — a future Claude Code release could change or remove it.
- Tab selection depends on the terminal exposing its tabs through the standard accessibility `AXTabGroup` API; terminals that don't will still get their window focused, just not a specific tab.

## License

MIT — see [LICENSE](LICENSE).
