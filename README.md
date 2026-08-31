# Herdr Prompt for Omarchy

Press a key anywhere, type one line, press Enter: a new coding agent starts on
it in the [Herdr](https://herdr.dev) workspace you picked, and Herdr comes to
the front so you watch it go.

![The Herdr Prompt overlay](preview.png)

## The problem it solves

Herdr is where your agents live, but the thought that deserves an agent rarely
arrives while you are looking at Herdr. It arrives in the browser, in a PDF, in
a chat. Acting on it means switching to Herdr, finding the right workspace,
finding a pane that is free — or splitting one — waiting for the agent to boot,
and only then typing the sentence you already had.

This plugin collapses that into the sentence. The overlay opens over whatever
you are doing, the workspace you are most likely to mean is already selected,
and everything after Enter is automatic.

## What happens when you press Enter

Nothing is hidden here — the whole sequence is [`prompt.sh`](prompt.sh), and it
is these five Herdr CLI calls:

1. **Find the working directory.** `herdr agent list` → the `cwd` of an agent
   already running in the target workspace. That is what makes a prompt sent to
   a project workspace land in the project. No agent there to borrow from means
   `$HOME`.
2. **Open a tab.** `herdr tab create --workspace <id> --cwd <dir> --focus`
3. **Come to the front.** `herdr workspace focus <id>`, then Hyprland raises the
   terminal window hosting Herdr. This happens *before* the slow step, so you
   see the agent boot rather than waiting on a still screen.
4. **Start the agent.** `herdr agent start <name> --kind <agent> --pane <id>` —
   returns once Herdr has confirmed the agent is ready for input. Which agent
   that is comes from `omarchy default agent`; see below. Herdr requires a name
   here, so a throwaway one is passed and then dropped with `herdr agent rename
   --clear`: a named agent is labelled by its name in Herdr's sidebar, and this
   one should read `claude` like every agent you started yourself.
5. **Send the prompt.** `herdr agent prompt <pane> "<your text>"`

Any step that fails stops the sequence and raises a desktop notification naming
it. Steps already done are not rolled back: if the agent fails to start, the tab
from step 2 stays open at a shell prompt, which is exactly where you want to be
to find out why.

## Why a new tab every time

The obvious design is to send the prompt to the agent already sitting in that
workspace. It is worse in every case that matters. A busy agent queues your
prompt behind its current turn; an agent parked on an approval dialog rejects it
outright (Herdr answers `agent_blocked`); and either way the conversation that
was already there gets buried under yours.

A dedicated tab costs the few seconds the agent needs to start and leaves
everything else exactly as it was. That is the trade this plugin makes.

## Requirements

| What | Why |
|---|---|
| Omarchy with the Quickshell plugin system | Hosts the overlay |
| [Herdr](https://herdr.dev) on `PATH`, server running | Every action goes through its CLI |
| Your `omarchy default agent` on `PATH` | The agent that gets started |
| Hyprland | Raising the Herdr window after sending |
| `jq` | Parsing Herdr's JSON responses |
| GNU coreutils (`timeout`) | Bounding the calls made while the overlay is open |

It makes no network requests. It talks to the local Herdr socket, and the only
state it changes is inside Herdr: one new tab per prompt you send.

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

The plugin ships no keybinding, because the key that is free on your machine is
not the key that is free on mine. Add one to `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + A", "Herdr Prompt", "omarchy-shell shell toggle io.github.abet-v.herdr-prompt '{}'")
```

`SUPER + A` is unbound in stock Omarchy. Confirm on yours with
`omarchy menu keybindings --print` before choosing.

## Use

| Key | Action |
|---|---|
| `Enter` | Send to the selected workspace |
| `Tab` / `Shift+Tab` | Move along the workspace row |
| `→` / `←` | Move along the row, once the caret cannot go further that way |
| Click | Select a workspace — or click outside the card to dismiss |
| `Esc` | Cancel |

The arrows are shared with the text caret, which has the first claim on them.
An empty field switches workspace on the first press; a field you have typed in
edits until the caret reaches the end, and only then moves along the row. `Tab`
switches unconditionally. Modified presses — `Shift` to select, `Ctrl` to jump a
word — belong to the field alone.

The row under the input lists your Herdr workspaces, read fresh from Herdr each
time the overlay opens. The **focused** one is preselected, so the common case
is type-and-Enter and the row is something you can ignore. `+ new space` creates
a workspace instead of using an existing one; it starts in `$HOME`.

## Which agent it starts

Whatever `omarchy default agent` reports — the choice you already made for the
machine, rather than a second one kept here:

```bash
omarchy default agent          # what it is now
omarchy default agent codex    # change it
```

The overlay names it in the placeholder, so the card tells you which agent the
prompt is about to reach. With no default set, Omarchy's own starting state,
the plugin uses `claude`.

Omarchy and Herdr do not offer quite the same list. The supported kinds are read
off your Herdr binary at send time, so a Herdr release that adds an agent works
without a change here — but a default Herdr cannot start (`crush`, as of Herdr
0.8) is refused before any tab is created, with a notification naming it.

## Labels in another language

Every user-facing string has an English default and can be overridden per
machine:

```bash
cd ~/.config/omarchy/plugins/io.github.abet-v.herdr-prompt
cp strings.example.json strings.local.json
```

`strings.local.json` is re-read every time the overlay is summoned, so an edit
applies on the next summon without restarting the shell, and it is git-ignored,
so `omarchy plugin update` leaves it alone. Any key you leave out falls back to
English. The overlay uses `placeholder`, `newSpace` and `hint`; the rest are the
failure notifications. `{agent}` in `placeholder`, `errorAgentStart` and
`errorUnsupportedAgent` is replaced with the agent's name.

## What the plugin will not read or send

Everything the overlay shows comes from outside it — Herdr's replies, the
overrides file, the text you type — so each of those is bounded before it is
used, and the same check runs again on the far side of every process boundary
rather than being trusted from the caller:

| Input | Bound |
|-------|-------|
| Any Herdr reply | 5s deadline, 64 KiB; over either, the call fails |
| Workspace row | 64 entries, ids matching `[A-Za-z0-9_-]{1,64}`, labels 64 chars with control characters stripped |
| `strings.local.json` | Opened once and checked on that same descriptor (regular file, owned by you, ≤ 16 KiB); known keys only, 200 chars each |
| Working directory | Absolute, control-character free, and still a directory — otherwise `$HOME` |
| Agent name | `[a-z][a-z0-9_-]{0,31}`, and one of the kinds your Herdr binary reports |
| Prompt | 4000 characters, capped by the input field and again before it reaches the helper's argv |

Labels and overrides are rendered as plain text, never as rich text, so nothing
coming back from Herdr can be markup.

## Troubleshooting

**The key does nothing.** Check the plugin is discovered and enabled with
`omarchy plugin list | grep herdr-prompt`, then try summoning it by hand:

```bash
omarchy-shell shell summon io.github.abet-v.herdr-prompt '{}'
```

If that works, the keybinding is the problem, not the plugin — `hyprctl
configerrors` after a `hyprctl reload`.

**The row shows only `+ new space`.** The workspace list came back empty, which
means the Herdr server is not reachable. `herdr status` should report
`status: running`.

**"Herdr cannot start X".** Your `omarchy default agent` is one Herdr has no
`--kind` for. Nothing was created; either pick a different default, or start
that agent in Herdr by hand.

**"X did not start in the new tab".** Either the agent is not on `PATH` for the
shell Herdr spawns, or it took longer than Herdr's 30-second readiness timeout
to reach an interactive prompt. The tab is still there with whatever the agent
printed — that is the fastest place to look.

**"the agent rejected the prompt".** Herdr refuses to type into an agent parked
on an approval dialog. On a tab this plugin just created that means the agent
stopped for something during startup; the tab shows what.

**The tab is created but Herdr stays in the background.** The window lookup
walks up from the `herdr` process to the first pid Hyprland knows a window for.
It gives up quietly if you are not on Hyprland, or if the client is not running
as a bare `herdr` (`--remote` sessions, for instance). The prompt is still
delivered.

## What it deliberately does not do

- **It does not touch existing agents.** Only ever creates.
- **It does not close or clean up anything.** Tabs it opens are yours to keep or
  close.
- **It does not remember your prompts.** No history, no file on disk. The text
  goes to Herdr and is gone from the overlay.
- **It does not pass approval flags to the agent.** It starts with your own
  configuration for it, whatever permission mode that is.

## Remove

```bash
omarchy plugin remove io.github.abet-v.herdr-prompt
```

Then drop the keybinding you added.

## License

MIT. See [LICENSE](LICENSE).
