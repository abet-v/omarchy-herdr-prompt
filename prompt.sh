#!/usr/bin/env bash

# Sends a prompt to a fresh Claude agent in a Herdr workspace.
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

# The workspace list, flattened for the overlay. An empty list rather than an
# error when the server is unreachable: the row then offers only "new space".
list_spaces() {
  local raw
  raw="$(timeout 2s "$HERDR" workspace list 2>/dev/null)" || { echo '{"spaces":[]}'; return; }
  "$JQ" -c '{
    spaces: [ (.result.workspaces // [])[] | {
      id: .workspace_id,
      label: (.label // .workspace_id),
      number: (.number // 0),
      focused: (.focused // false)
    } ]
  }' <<<"$raw" 2>/dev/null || echo '{"spaces":[]}'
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

# The new tab inherits the workspace's working directory, taken from an agent
# already running there. With no such agent, Claude starts in $HOME.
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

# Raised before agent start, which blocks until Claude is ready: the window is
# already up front and the agent is seen booting.
[[ -n $workspace ]] && "$HERDR" workspace focus "$workspace" >/dev/null 2>&1
focus_herdr_window

# The name must match [a-z][a-z0-9_-]{0,31} and be unique among live agents; a
# timestamp is enough to keep two launches apart.
name="prompt-$(date +%s)"

"$HERDR" agent start "$name" --kind claude --pane "$pane" >/dev/null 2>&1 ||
  die "$(msg errorAgentStart 'Claude did not start in the new tab')"

"$HERDR" agent prompt "$pane" "$prompt" >/dev/null 2>&1 ||
  die "$(msg errorPrompt 'the agent rejected the prompt')"
