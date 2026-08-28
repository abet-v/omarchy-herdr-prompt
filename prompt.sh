#!/usr/bin/env bash

# Sends a prompt to a fresh coding agent in a Herdr workspace.
#
# Called by the overlay (PromptFlow.qml): --spaces feeds the workspace row,
# then the overlay re-runs this with the chosen workspace and the typed text.
# A new tab is created rather than talking to an agent already running there,
# so a conversation in progress is never interrupted.
#
# Usage:
#   prompt.sh --spaces
#   prompt.sh <workspace-id|new> <prompt...>

set -uo pipefail

PLUGIN_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
STRINGS="$PLUGIN_DIR/strings.local.json"

OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}"
HERDR="$(command -v herdr || echo /usr/bin/herdr)"
JQ="$(command -v jq || echo /usr/bin/jq)"

# Same optional override file the overlay reads, so an install speaking another
# language gets its notifications in that language too.
msg() {
  local override=""
  [ -r "$STRINGS" ] && override="$("$JQ" -r --arg k "$1" '.[$k] // empty' "$STRINGS" 2>/dev/null)"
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
# one. Omarchy ships with no default picked, hence the claude fallback.
resolve_agent() {
  local agent=""
  if command -v omarchy-default-agent >/dev/null 2>&1; then
    agent="$(omarchy-default-agent 2>/dev/null | head -1 | sed 's/[[:space:]]//g')"
  fi
  printf '%s' "${agent:-claude}"
}

# Read the supported kinds off the binary rather than hardcoding them, so a
# Herdr release that adds an agent needs no change here. Omarchy offers at
# least one agent Herdr cannot start (crush), which is why this is checked.
herdr_supports_kind() {
  "$HERDR" agent start --help 2>&1 |
    tr '\n' ' ' |
    sed -n 's/.*\[possible values: \([^]]*\)\].*/\1/p' |
    tr ',' '\n' |
    sed 's/[[:space:]]//g' |
    grep -qx -- "$1"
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

# The workspace list, flattened for the overlay. An empty list rather than an
# error when the server is unreachable: the row then offers only "new space".
list_spaces() {
  local agent name raw fallback
  agent="$(resolve_agent)"
  name="$(agent_display "$agent")"
  fallback="$("$JQ" -cn --arg a "$agent" --arg n "$name" '{agent: $a, agentName: $n, spaces: []}')"

  raw="$(timeout 2s "$HERDR" workspace list 2>/dev/null)" || { printf '%s\n' "$fallback"; return; }
  "$JQ" -c --arg a "$agent" --arg n "$name" '{
    agent: $a,
    agentName: $n,
    spaces: [ (.result.workspaces // [])[] | {
      id: .workspace_id,
      label: (.label // .workspace_id),
      number: (.number // 0),
      focused: (.focused // false)
    } ]
  }' <<<"$raw" 2>/dev/null || printf '%s\n' "$fallback"
}

# Herdr runs inside a terminal; it is that terminal's window that has to be
# raised, not the herdr process. How far below the window it sits depends on how
# it was started, so walk the ancestors and stop at the first pid Hyprland
# reports a window for.
focus_herdr_window() {
  command -v hyprctl >/dev/null 2>&1 || return 0

  local client window_pids pid
  client="$(pgrep -f '^(/usr/bin/)?herdr$' | head -1)"
  [ -n "$client" ] || return 0

  window_pids="$(hyprctl clients -j 2>/dev/null | "$JQ" -r '.[].pid')"
  [ -n "$window_pids" ] || return 0

  pid="$client"
  while [ -n "$pid" ] && [ "$pid" != "1" ]; do
    if printf '%s\n' "$window_pids" | grep -qx -- "$pid"; then
      hyprctl dispatch focuswindow "pid:$pid" >/dev/null 2>&1
      return 0
    fi
    pid="$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')"
  done
}

if [[ ${1:-} == "--spaces" ]]; then
  list_spaces
  exit 0
fi

target="${1:-}"
shift || true
prompt="$*"

[[ -n $target ]] || die "$(msg errorNoTarget 'no target workspace given')"
[[ -n ${prompt//[[:space:]]/} ]] || exit 0

# Checked before anything is created, so an agent Herdr cannot start leaves no
# empty tab behind — just a notification naming what to fix.
AGENT="$(resolve_agent)"
herdr_supports_kind "$AGENT" ||
  die "$(with_agent "$(msg errorUnsupportedAgent 'Herdr cannot start {agent}')" "$(agent_display "$AGENT")")"

# The new tab inherits the workspace's working directory, taken from an agent
# already running there. With no such agent, it starts in $HOME.
cwd="$HOME"
if [[ $target != "new" ]]; then
  found="$(timeout 2s "$HERDR" agent list 2>/dev/null |
    "$JQ" -r --arg ws "$target" '[(.result.agents // [])[] | select(.workspace_id == $ws) | .cwd] | first // empty')"
  [[ -n $found && -d $found ]] && cwd="$found"
fi

if [[ $target == "new" ]]; then
  response="$("$HERDR" workspace create --cwd "$cwd" --focus 2>&1)" || die "$(msg errorWorkspace 'could not create the workspace')"
  workspace="$("$JQ" -r '.result.workspace.workspace_id // empty' <<<"$response")"
else
  workspace="$target"
  response="$("$HERDR" tab create --workspace "$workspace" --cwd "$cwd" --focus 2>&1)" || die "$(msg errorTab 'could not create the tab')"
fi

pane="$("$JQ" -r '.result.root_pane.pane_id // empty' <<<"$response")"
[[ -n $pane ]] || die "$(msg errorNoPane 'Herdr returned no pane')"

# Raised before agent start, which blocks until the agent is ready: the window
# is already up front and the agent is seen booting.
[[ -n $workspace ]] && "$HERDR" workspace focus "$workspace" >/dev/null 2>&1
focus_herdr_window

# `agent start` requires a name, which must match [a-z][a-z0-9_-]{0,31} and be
# unique among live agents; a timestamp keeps two launches apart.
name="prompt-$(date +%s)"

"$HERDR" agent start "$name" --kind "$AGENT" --pane "$pane" >/dev/null 2>&1 ||
  die "$(with_agent "$(msg errorAgentStart '{agent} did not start in the new tab')" "$(agent_display "$AGENT")")"

# Herdr's sidebar labels an agent by its name when it has one, so leaving that
# timestamp in place would show "prompt-1787922..." where every other agent
# reads "claude". The name has done its job once the agent is up; targeting is
# by pane id from here on.
"$HERDR" agent rename "$pane" --clear >/dev/null 2>&1 || true

"$HERDR" agent prompt "$pane" "$prompt" >/dev/null 2>&1 ||
  die "$(msg errorPrompt 'the agent rejected the prompt')"
