# Herdr Prompt for Omarchy

A centered prompt overlay for [Herdr](https://herdr.dev). One keypress, one line
to type, and the prompt starts a fresh Claude agent in the workspace of your
choice — without leaving whatever you were doing to go find a terminal.

![The Herdr Prompt overlay](preview.png)

The workspace row sits under the input. The focused Herdr workspace is
preselected, so the common case is type-and-Enter; `Tab` walks the row when the
work belongs somewhere else, and `+ new space` creates one.

## Why a new tab

The prompt always lands in a tab of its own. Talking to an agent already running
in the workspace would either queue behind its current turn or be rejected
outright if it sits at an approval dialog — and it would bury a conversation you
may still want. A new tab costs the few seconds Claude needs to boot and leaves
everything else untouched.

## Requirements

- Omarchy with the Quickshell plugin system
- [Herdr](https://herdr.dev) on `PATH`, with its server running
- The `claude` CLI on `PATH`
- Hyprland, for raising the Herdr window after sending
- `jq`
- GNU coreutils (`timeout`)

It makes no network requests. It reads the workspace list from the local Herdr
socket and writes nothing outside Herdr itself.

## Install

Review the source before installing. Omarchy plugins run as unsandboxed code
inside the long-running shell process.

```bash
omarchy plugin add https://github.com/abet-v/omarchy-herdr-prompt.git --enable
```

If it was installed without `--enable`:

```bash
omarchy plugin enable io.github.abet-v.herdr-prompt
```

### Bind a key

The plugin ships no keybinding — pick your own in `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + A", "Herdr Prompt", "omarchy-shell shell toggle io.github.abet-v.herdr-prompt '{}'")
```

`SUPER + A` is unbound in stock Omarchy. Check yours with
`omarchy menu keybindings --print` before choosing.

## Use

| Key | Action |
|---|---|
| `Enter` | Send the prompt to the selected workspace |
| `Tab` / `Shift+Tab` | Move along the workspace row |
| Click | Select a workspace, or dismiss by clicking outside the card |
| `Esc` | Cancel |

On send, the plugin creates a tab in the target workspace, starts `claude` in
it, submits the prompt, then focuses that workspace and raises the terminal
window hosting Herdr, so you watch the agent start.

The new tab inherits its working directory from an agent already running in that
workspace, which is what makes a prompt sent to a project workspace land in the
project. With no agent there to borrow from, Claude starts in `$HOME`.

## Labels in another language

Every user-facing string has an English default and can be overridden per
machine. Copy the example and edit it:

```bash
cd ~/.config/omarchy/plugins/io.github.abet-v.herdr-prompt
cp strings.example.json strings.local.json
```

`strings.local.json` is watched, so edits apply without restarting the shell,
and it is git-ignored, so `omarchy plugin update` leaves it alone. Any key you
omit falls back to English. The overlay reads `placeholder`, `newSpace` and
`hint`; the rest are the failure notifications.

## Remove

```bash
omarchy plugin remove io.github.abet-v.herdr-prompt
```

Then drop the keybinding you added.

## License

MIT. See [LICENSE](LICENSE).
