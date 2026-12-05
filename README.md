# rex-annotate (inline)

Annotate terminal output in [Rex](https://www.superlogical.com/rex) and drop each note straight into your coding agent's input.

A fork of [alecharmon/rex-annotate](https://github.com/alecharmon/rex-annotate) without the side pane and without the pending list. Each annotation is pasted into the pane you selected it from, right away, so the agent's prompt fills up as you read.

Say your agent replies:

```
⏺ I found three ways to fix the flaky login test:
  1. Retry the request up to 3 times.
  2. Mock the auth server in the test.
  3. Increase the timeout from 5s to 30s.
  I'd go with option 2. I also bumped axios to 1.8.0 while I was in there.
```

Turn on annotate mode, select a sentence, type a note, press Enter. Repeat. The agent's input now holds:

```
> Mock the auth server in the test.
yes

> I also bumped axios to 1.8.0 while I was in there.
no — revert that, keep this change to the test fix

```

Nothing is sent. Edit it if you like, then press Enter yourself.

## Install

```sh
mkdir -p ~/.config/rex
curl -o ~/.config/rex/annotate.lua https://raw.githubusercontent.com/aliev/rex-annotate/main/annotate.lua
echo 'require("annotate").setup()' >> ~/.config/rex/init.lua
rex config reload
```

## Use

1. Press `cmd+shift+a`. The mode is on for the current tab, which is labelled `✎ ANNOTATE` (its own name follows, if it has one). Each tab turns it on and off on its own; selections in other tabs are ignored.
2. Select text in a pane and either let go of the mouse (with **Copy on Selection** on, in Rex Settings → Terminal → Selection) or press `cmd+c`.
3. A note field opens in the command palette. Type the note and press Enter. `Esc` or an empty note cancels.
4. The quote and the note are typed into that pane's input, where you can still edit them.
5. Press `cmd+shift+a` in the same tab to turn the mode off. Closing the tab turns it off too.

The text is typed, not pasted, so Claude Code shows it in full instead of collapsing it into a `[Pasted text #1 +4 lines]` chip, and you can review and edit every annotation before sending. Newlines are typed as Option+Enter (`ESC` `CR`), which Claude Code treats as a new line rather than send.

Multi-line selections get `> ` on every line. The quote is pasted exactly as the terminal rendered it, indentation included.

**Annotate: Add Note to Copied Text** in the command palette annotates whatever is on the clipboard, without the mode.

## Configure

```lua
require("annotate").setup{
  keys = { mode = "alt+cmd+a" }, -- false leaves it unbound
  input = "type", -- or "paste": one bracketed paste, safer outside agents
  rex = nil, -- path to the rex binary, if it isn't found on its own
}
```

## How it works

Config actions can't hear Rex events, so annotate mode starts a small `rex do` watcher in the background, one per tab. It ends when the mode is turned off or the tab is closed: the mode is on while that tab's `$XDG_STATE_HOME/rex-annotate.<window>.on` (default `~/.local/state`) holds the watcher's token.

A selection reaches the watcher in one of two ways:

- **Events.** Copy on Selection sends `selection_copied`; programs that copy with OSC 52 send `clipboard_written`. Both name the pane.
- **The clipboard.** `cmd+c` in the Rex app never reaches the server, so the watcher polls `pbpaste` every half second and uses the focused pane. It only reacts while Rex is the frontmost app, so copies in a browser or editor are ignored.

The same text arriving both ways within a few seconds opens the prompt once.

## Limits

- macOS only: the clipboard path uses `pbpaste` and `lsappinfo`.
- Panes on remote Rex servers aren't supported.
- The prompt opens in the command palette, not next to the selection.
- Annotated text isn't highlighted in the terminal. Rex has no API for that.
- Copying the same text twice within 3 seconds opens the prompt once.
- `cmd+c` is seen through the clipboard, which doesn't say where the copy came from. Only the tab where the mode was turned on last reacts to it, and only while that tab is the active one in its session. Copy on Selection has no such limit: its events name the pane.
- Typed input is meant for agent prompts. In a shell, Option+Enter may run the line instead of adding one: use `input = "paste"` there.

## License

MIT, as the original.
