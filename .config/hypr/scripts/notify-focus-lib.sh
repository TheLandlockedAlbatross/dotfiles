#!/bin/bash

# Shared state and daemon helpers for the notify-focus auto-focus feature.
# Sourced by notify-focus-tag.sh (toggle), notify-focus-list.sh (popup),
# and notify-focus-menu.sh (omarchy dropdown). All notifications go through
# the omarchy shell (omarchy-notification-send), never mako or notify-send.

NF_STATE_FILE="/tmp/hypr-notify-focus-tags"
NF_DAEMON_SCRIPT="$HOME/.config/hypr/scripts/notify-focus-daemon.sh"
NF_DAEMON_PID_FILE="/tmp/hypr-notify-focus-daemon.pid"
# Same file workspace-switch.sh uses, so the workspace hotkey toggles back to
# wherever auto-focus pulled you away from.
NF_PREV_FILE="/tmp/hypr-workspace-prev"

nf_init() { [[ ! -f "$NF_STATE_FILE" ]] && echo '[]' > "$NF_STATE_FILE"; }

# nf_record_prev <from_workspace> <to_workspace> — only records a "previous"
# when the jump actually crossed workspaces.
nf_record_prev() {
  [[ -n "$1" && "$1" != "null" && "$1" != "$2" ]] && echo "$1" > "$NF_PREV_FILE"
  return 0
}

# Where the omarchy shell records the toasts it has on screen. The layout
# depends on the shell version, and nf_live_toasts is the only reader of it:
#   4.5+   live.json, one array of rows, oldest first (beside history.json
#          and quiet.json). A replaced toast keeps its place in the array.
#   4.0.x  one compact JSON file per toast, <timestamp-ms>-<id>.json, so the
#          name order is the arrival order.
# Both carry the fields used here: app, summary and originalId (the id
# omarchy-notification-send -p prints). NF_NOTIFY_STATE_DIR overrides the
# folder for tests.
NF_NOTIFY_STATE_DIR="${NF_NOTIFY_STATE_DIR:-$HOME/.local/state/omarchy/notifications}"

# nf_live_toasts — print the toasts on screen as one JSON array, oldest first,
# each row {app, summary, originalId}. Prints [] when there are none or the
# state cannot be read (a file caught mid-write reads as nothing this time).
nf_live_toasts() {
  local dir="$NF_NOTIFY_STATE_DIR" rows files f
  if [[ -f "$dir/live.json" ]]; then
    rows=$(jq -c 'if type == "array" then map({app, summary, originalId}) else [] end' \
      "$dir/live.json" 2>/dev/null)
  else
    files=()
    for f in "$dir"/[0-9]*-[0-9]*.json; do [[ -f "$f" ]] && files+=("$f"); done
    if ((${#files[@]})); then
      rows=$(jq -cs 'map({app, summary, originalId})' "${files[@]}" 2>/dev/null)
    fi
  fi
  printf '%s\n' "${rows:-[]}"
}

# nf_newest_toast_is <summary> — true when the newest toast on screen has
# this summary.
nf_newest_toast_is() {
  nf_live_toasts | jq -e --arg s "$1" 'length > 0 and .[-1].summary == $s' >/dev/null 2>&1
}

# nf_toast_on_screen <id> <app> — true while toast <id> from <app> is on screen.
nf_toast_on_screen() {
  [[ "$1" =~ ^[0-9]+$ ]] || return 1
  nf_live_toasts | jq -e --argjson id "$1" --arg app "$2" \
    'any(.[]; .app == $app and .originalId == $id)' >/dev/null 2>&1
}

# nf_toast <glyph> <headline> [description] — a stock Omarchy confirmation toast
# (same look as "Theme changed" and friends; shows through do-not-disturb).
nf_toast() { omarchy-notification-send -g "$1" "$2" "${3:-}"; }

# nf_label <address> — the window's title as a person would name it, falling
# back to its class. Never the address.
nf_label() {
  hyprctl clients -j | jq -r --arg a "$1" \
    '.[] | select(.address == $a) | (if (.title // "") != "" then .title else (.class // "window") end) | .[0:60]'
}

nf_alert_file() { echo "/tmp/hypr-notify-focus-alert-${1//x/}"; }

# Tier 2: a persistent, clickable toast instead of a switch. It names the window
# (headline) and where it is (description); clicking it jumps there. The toast's
# id is remembered per window so a repeat updates the one already on screen
# rather than stacking another. Shared by the daemon and the Claude Code
# notification hook, which dedupes across the two trigger paths as well.
nf_raise_alert() {
  local addr="$1" win ws class title idfile id
  win=$(hyprctl clients -j | jq -c --arg a "$addr" '.[] | select(.address == $a)')
  [[ -z "$win" ]] && return 0
  # name when the workspace has no id (special/named workspaces on Hyprland 0.57)
  ws=$(jq -r '.workspace.id // .workspace.name' <<<"$win")
  class=$(jq -r '.class // "window"' <<<"$win")
  title=$(jq -r '(if (.title // "") != "" then .title else (.class // "window") end) | .[0:60]' <<<"$win")
  idfile=$(nf_alert_file "$addr")
  id=$(cat "$idfile" 2>/dev/null)
  # Only reuse the id while that toast is still ours and still on screen; ids
  # restart from 1 with the shell, so a stale one could name someone else's.
  if ! nf_toast_on_screen "$id" notify-focus; then
    id=0
  fi
  # app-name notify-focus: the daemon skips its own alerts by that name.
  # Critical urgency is what keeps the toast up until it is clicked or dismissed.
  omarchy-notification-send --app-name notify-focus -g 󰂚 -u critical -r "$id" -p \
    "$title" "Workspace $ws · $class" \
    --exec "$HOME/.config/hypr/scripts/notify-focus-goto.sh" "$addr" > "$idfile" 2>/dev/null
  return 0
}

nf_is_tagged() {
  jq -e --arg addr "$1" '.[] | select(.address == $addr)' "$NF_STATE_FILE" > /dev/null 2>&1
}

# Echo the tier (1 or 2) of a tagged window, or nothing if untagged.
nf_tier() {
  jq -r --arg addr "$1" '.[] | select(.address == $addr) | (.tier // 1)' "$NF_STATE_FILE" 2>/dev/null
}

# nf_tag <address> <pid> <class> <title> [tier]  — tier defaults to 1.
# Re-tagging an already-tagged window updates its tier.
nf_tag() {
  local addr="$1" pid="$2" class="$3" title="$4" tier="${5:-1}" tmp
  tmp=$(mktemp)
  jq --arg addr "$addr" --argjson pid "$pid" --arg class "$class" --arg title "$title" --argjson tier "$tier" \
    '[.[] | select(.address != $addr)] + [{"address": $addr, "pid": $pid, "class": $class, "title": $title, "tier": $tier}]' \
    "$NF_STATE_FILE" > "$tmp" && mv "$tmp" "$NF_STATE_FILE"
  nf_start_daemon
}

nf_untag() {
  local tmp
  tmp=$(mktemp)
  jq --arg addr "$1" '[.[] | select(.address != $addr)]' "$NF_STATE_FILE" > "$tmp" && mv "$tmp" "$NF_STATE_FILE"
  rm -f "$(nf_alert_file "$1")"
  nf_stop_daemon_if_empty
}

# Drop tags whose windows have closed.
nf_prune() {
  local clients tmp
  clients=$(hyprctl clients -j)
  tmp=$(mktemp)
  jq --argjson clients "$clients" \
    '[.[] | select(.address as $a | $clients | any(.address == $a))]' \
    "$NF_STATE_FILE" > "$tmp" && mv "$tmp" "$NF_STATE_FILE"
  nf_stop_daemon_if_empty
}

nf_start_daemon() {
  if [[ ! -f "$NF_DAEMON_PID_FILE" ]] || ! kill -0 "$(cat "$NF_DAEMON_PID_FILE" 2>/dev/null)" 2>/dev/null; then
    # Detached, so it outlives the keybind that started it. The daemon's own
    # flock makes a redundant start harmless.
    setsid "$NF_DAEMON_SCRIPT" >/dev/null 2>&1 &
    disown 2>/dev/null
  fi
}

nf_stop_daemon_if_empty() {
  local remaining
  remaining=$(jq length "$NF_STATE_FILE" 2>/dev/null)
  if [[ "$remaining" -eq 0 ]] && [[ -f "$NF_DAEMON_PID_FILE" ]]; then
    kill "$(cat "$NF_DAEMON_PID_FILE")" 2>/dev/null
    rm -f "$NF_DAEMON_PID_FILE"
  fi
}
