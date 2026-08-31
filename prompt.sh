#!/usr/bin/env bash

# Sends a prompt to a fresh coding agent in a Herdr workspace.
#
# Called by the overlay (PromptFlow.qml): --spaces feeds the workspace row,
# --strings feeds the label overrides, then the overlay re-runs this with the
# chosen workspace and the typed text. A new tab is created rather than talking
# to an agent already running there, so a conversation in progress is never
# interrupted.
#
# Every value that crosses a process boundary here — a Herdr reply, the
# overrides file, the argv the overlay hands over — is read under a deadline,
# capped in bytes and checked against the shape it is supposed to have, before
# it reaches a shell variable, the overlay or Herdr itself.
#
# Usage:
#   prompt.sh --spaces
#   prompt.sh --strings
#   prompt.sh <workspace-id|new> <prompt...>

set -uo pipefail

PLUGIN_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STRINGS="$PLUGIN_DIR/strings.local.json"

OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}"
HERDR="$(command -v herdr || echo /usr/bin/herdr)"
JQ="$(command -v jq || echo /usr/bin/jq)"

# Limits. Sized well above anything a real install produces, so they bite only
# on a runaway or hostile producer.
readonly MAX_REPLY_BYTES=65536    # one Herdr reply
readonly MAX_STRINGS_BYTES=16384  # strings.local.json
readonly MAX_SPACES=64            # workspaces offered in the row
readonly MAX_LABEL_CHARS=64
readonly MAX_VALUE_CHARS=200      # one override string
readonly MAX_PROMPT_CHARS=4000    # kept in step with the overlay's input cap
readonly HERDR_DEADLINE=5         # seconds, every Herdr call

# Ids as Herdr mints them: "w3" for a workspace, "wC:p1" for a pane.
readonly ID_RE='^[A-Za-z0-9_-]{1,64}$'
readonly PANE_RE='^[A-Za-z0-9_:-]{1,64}$'
# `agent start` accepts this shape for a name; the kinds it accepts are read
# off the binary further down.
readonly AGENT_RE='^[a-z][a-z0-9_-]{0,31}$'

# The only keys the plugin renders. An overrides file naming anything else has
# the extra keys dropped rather than carried into the overlay.
readonly STRING_KEYS='["placeholder","newSpace","hint","errorTitle","errorNoTarget","errorWorkspace","errorTab","errorNoPane","errorAgentStart","errorPrompt","errorUnsupportedAgent","errorPromptTooLong","errorBadTarget"]'

# One deadline and one byte cap for every Herdr call, so no reply can hang the
# overlay or grow a shell variable without bound. A producer that overruns the
# cap loses the tail to SIGPIPE and fails the call, which is the outcome we
# want for a reply that size.
herdr() {
  timeout "${HERDR_DEADLINE}s" "$HERDR" "$@" 2>/dev/null | head -c "$MAX_REPLY_BYTES"
}

# Reads the overrides file at most once per run, through the descriptor it was
# opened on. The checks run on /proc/self/fd, so they describe the inode that
# is about to be read: a symlink swapped in after the open changes nothing.
STRINGS_JSON=""
STRINGS_LOADED=0
load_strings() {
  [ "$STRINGS_LOADED" = 1 ] && return
  STRINGS_LOADED=1
  STRINGS_JSON="{}"

  local fd raw meta kind owner size
  exec {fd}<"$STRINGS" 2>/dev/null || return
  meta="$(stat -L -c '%F|%u|%s' "/proc/self/fd/$fd" 2>/dev/null)" || { exec {fd}<&-; return; }
  IFS='|' read -r kind owner size <<<"$meta"

  if [ "$kind" = "regular file" ] && [ "$owner" = "$(id -u)" ] &&
    [ "${size:-0}" -le "$MAX_STRINGS_BYTES" ]; then
    raw="$(head -c "$MAX_STRINGS_BYTES" <&"$fd")"
  fi
  exec {fd}<&-
  [ -n "${raw:-}" ] || return

  # Known keys only, string values only, control characters out, length capped:
  # what survives is safe to drop into a plain-text label.
  STRINGS_JSON="$("$JQ" -c --argjson keys "$STRING_KEYS" --argjson max "$MAX_VALUE_CHARS" '
    if type == "object" then
      with_entries(select((.key | IN($keys[])) and (.value | type) == "string"))
      | with_entries(.value |= (gsub("[[:cntrl:]]"; " ") | .[0:$max]))
    else {} end
  ' <<<"$raw" 2>/dev/null)" || STRINGS_JSON="{}"
  [ -n "$STRINGS_JSON" ] || STRINGS_JSON="{}"
}

# Same overrides the overlay reads, so an install speaking another language
# gets its notifications in that language too.
msg() {
  load_strings
  local override
  override="$("$JQ" -r --arg k "$1" '.[$k] // empty' <<<"$STRINGS_JSON" 2>/dev/null)"
  printf '%s' "${override:-$2}"
}

notify() {
  "$OMARCHY_PATH/bin/omarchy-notification-send" -g "󰚩" "$(msg errorTitle 'Herdr Prompt')" "$1" >/dev/null 2>&1 || true
}

die() {
  notify "$1"
  echo "prompt.sh: $1" >&2
  exit 1
}

# Which agent to start: whatever `omarchy default agent` is set to, so this
# follows the choice already made for the machine instead of keeping a second
# one. Omarchy ships with no default picked, hence the claude fallback — which
# also catches a name that is not one Herdr could be asked to start.
resolve_agent() {
  local agent=""
  if command -v omarchy-default-agent >/dev/null 2>&1; then
    agent="$(timeout 2s omarchy-default-agent 2>/dev/null | head -c 64 | head -1 | tr -d '[:space:]')"
  fi
  [[ $agent =~ $AGENT_RE ]] || agent=""
  printf '%s' "${agent:-claude}"
}

# Read the supported kinds off the binary rather than hardcoding them, so a
# Herdr release that adds an agent needs no change here. Omarchy offers at
# least one agent Herdr cannot start (crush), which is why this is checked.
herdr_supports_kind() {
  local kinds
  kinds="$(timeout "${HERDR_DEADLINE}s" "$HERDR" agent start --help 2>&1 |
    head -c "$MAX_REPLY_BYTES" | tr '\n' ' ' |
    sed -n 's/.*\[possible values: \([^]]*\)\].*/\1/p')"
  [ -n "$kinds" ] || return 1
  [[ ",${kinds//[[:space:]]/}," == *",$1,"* ]]
}

# Display name for the overlay placeholder. Anything unlisted just gets its
# first letter capitalized, which reads correctly for most agent names.
agent_display() {
  case "$1" in
    claude) printf 'Claude' ;;
    codex) printf 'Codex' ;;
    gemini) printf 'Gemini' ;;
    opencode) printf 'OpenCode' ;;
    copilot) printf 'Copilot' ;;
    grok) printf 'Grok' ;;
    omp) printf 'Oh My Pi' ;;
    pi) printf 'Pi' ;;
    *) printf '%s%s' "$(printf '%s' "${1:0:1}" | tr '[:lower:]' '[:upper:]')" "${1:1}" ;;
  esac
}

# Substitutes {agent} in an overridable message.
with_agent() {
  printf '%s' "${1//\{agent\}/$2}"
}

# The workspace list, flattened for the overlay: ids that do not look like ids
# are dropped, labels lose their control characters and their tail, and the row
# stops at MAX_SPACES entries. An empty list rather than an error when the
# server is unreachable: the row then offers only "new space".
list_spaces() {
  local agent name raw fallback out
  agent="$(resolve_agent)"
  name="$(agent_display "$agent")"
  fallback="$("$JQ" -cn --arg a "$agent" --arg n "$name" '{agent: $a, agentName: $n, spaces: []}')"

  raw="$(herdr workspace list)" || { printf '%s\n' "$fallback"; return; }
  out="$("$JQ" -c --arg a "$agent" --arg n "$name" \
    --argjson maxSpaces "$MAX_SPACES" --argjson maxLabel "$MAX_LABEL_CHARS" '{
    agent: $a,
    agentName: $n,
    spaces: [ (.result.workspaces // [])[]
      | select((.workspace_id | type) == "string")
      | select(.workspace_id | test("^[A-Za-z0-9_-]{1,64}$"))
      | {
          id: .workspace_id,
          label: ((if (.label | type) == "string" then .label else .workspace_id end)
                   | gsub("[[:cntrl:]]"; " ") | .[0:$maxLabel]),
          number: (if (.number | type) == "number" and .number >= 0 and .number <= 9999
                   then (.number | floor) else 0 end),
          focused: (.focused == true)
        }
    ][0:$maxSpaces]
  }' <<<"$raw" 2>/dev/null)" || out=""
  printf '%s\n' "${out:-$fallback}" | head -c "$MAX_REPLY_BYTES"
}

# Herdr runs inside a terminal; it is that terminal's window that has to be
# raised, not the herdr process. How far below the window it sits depends on how
# it was started, so walk the ancestors and stop at the first pid Hyprland
# reports a window for.
focus_herdr_window() {
  command -v hyprctl >/dev/null 2>&1 || return 0

  local client window_pids pid hops
  client="$(pgrep -f '^(/usr/bin/)?herdr$' | head -1)"
  [[ $client =~ ^[0-9]{1,7}$ ]] || return 0

  window_pids="$(timeout 2s hyprctl clients -j 2>/dev/null | head -c "$MAX_REPLY_BYTES" |
    "$JQ" -r '.[].pid' 2>/dev/null)"
  [ -n "$window_pids" ] || return 0

  pid="$client"
  hops=0
  while [ -n "$pid" ] && [ "$pid" != "1" ] && [ "$hops" -lt 32 ]; do
    if printf '%s\n' "$window_pids" | grep -qx -- "$pid"; then
      hyprctl dispatch focuswindow "pid:$pid" >/dev/null 2>&1
      return 0
    fi
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
    hops=$((hops + 1))
  done
}

case "${1:-}" in
  --spaces)
    list_spaces
    exit 0
    ;;
  --strings)
    load_strings
    printf '%s\n' "$STRINGS_JSON"
    exit 0
    ;;
esac

target="${1:-}"
shift || true
prompt="$*"

[[ -n $target ]] || die "$(msg errorNoTarget 'no target workspace given')"
# Checked again here, not only in the overlay: this script is a program of its
# own and the id is about to be handed to Herdr.
[[ $target == "new" || $target =~ $ID_RE ]] ||
  die "$(msg errorBadTarget 'not a valid workspace id')"
[[ -n ${prompt//[[:space:]]/} ]] || exit 0
[[ ${#prompt} -le $MAX_PROMPT_CHARS ]] ||
  die "$(msg errorPromptTooLong 'the prompt is too long to send')"

# Checked before anything is created, so an agent Herdr cannot start leaves no
# empty tab behind — just a notification naming what to fix.
AGENT="$(resolve_agent)"
herdr_supports_kind "$AGENT" ||
  die "$(with_agent "$(msg errorUnsupportedAgent 'Herdr cannot start {agent}')" "$(agent_display "$AGENT")")"

# The new tab inherits the workspace's working directory, taken from an agent
# already running there. Only an absolute path that is still a directory is
# used; anything else falls back to $HOME.
cwd="$HOME"
if [[ $target != "new" ]]; then
  found="$(herdr agent list |
    "$JQ" -r --arg ws "$target" --argjson max 4096 '
      [ (.result.agents // [])[]
        | select(.workspace_id == $ws)
        | select((.cwd | type) == "string")
        | select(.cwd | test("^/[^[:cntrl:]]*$"))
        | select(.cwd | length <= $max)
        | .cwd ] | first // empty' 2>/dev/null)"
  [[ -n $found && -d $found ]] && cwd="$found"
fi

if [[ $target == "new" ]]; then
  response="$(herdr workspace create --cwd "$cwd" --focus)" || die "$(msg errorWorkspace 'could not create the workspace')"
  workspace="$("$JQ" -r '.result.workspace.workspace_id // empty' <<<"$response" 2>/dev/null)"
  [[ $workspace =~ $ID_RE ]] || workspace=""
else
  workspace="$target"
  response="$(herdr tab create --workspace "$workspace" --cwd "$cwd" --focus)" || die "$(msg errorTab 'could not create the tab')"
fi

pane="$("$JQ" -r '.result.root_pane.pane_id // empty' <<<"$response" 2>/dev/null)"
[[ $pane =~ $PANE_RE ]] || die "$(msg errorNoPane 'Herdr returned no pane')"

# Raised before agent start, which blocks until the agent is ready: the window
# is already up front and the agent is seen booting.
[[ -n $workspace ]] && herdr workspace focus "$workspace" >/dev/null 2>&1
focus_herdr_window

# `agent start` requires a name, which must match [a-z][a-z0-9_-]{0,31} and be
# unique among live agents; a timestamp keeps two launches apart.
name="prompt-$(date +%s)"

# Starting the agent and its first prompt both run well past the read deadline
# the other calls use, so they get their own, wider one.
timeout 120s "$HERDR" agent start "$name" --kind "$AGENT" --pane "$pane" >/dev/null 2>&1 ||
  die "$(with_agent "$(msg errorAgentStart '{agent} did not start in the new tab')" "$(agent_display "$AGENT")")"

# Herdr's sidebar labels an agent by its name when it has one, so leaving that
# timestamp in place would show "prompt-1787922..." where every other agent
# reads "claude". The name has done its job once the agent is up; targeting is
# by pane id from here on.
herdr agent rename "$pane" --clear >/dev/null 2>&1 || true

timeout 30s "$HERDR" agent prompt "$pane" "$prompt" >/dev/null 2>&1 ||
  die "$(msg errorPrompt 'the agent rejected the prompt')"
