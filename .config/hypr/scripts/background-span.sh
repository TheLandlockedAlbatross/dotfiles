#!/bin/bash
# Span the current background across all displays while individual workspace
# backgrounds are off. The drawing is done by the tla.background shell plugin
# (a clone of omarchy.background with a span mode): each screen shows its own
# slice of one image cover-fitted to the bounding box of every display, and
# background switches play one door reveal across all of them. This script
# only keeps the state file and tells the shell; the plugin re-reads the file
# whenever the shell starts.
#
# State lives outside omarchy's toggles dir (omarchy 4 prunes flags it doesn't
# own, see the workspace-backgrounds incident).
#
#   background-span.sh toggle|on|off   flip/set span mode
#   background-span.sh paint           push the current state to the shell (no notification)

STATE_FILE=~/.local/state/background-span-on
WS_BG_STATE=~/.local/state/workspace-backgrounds-on

span_on() { [[ -f $STATE_FILE ]]; }
individual_on() { [[ -f $WS_BG_STATE ]]; }

# The shell is the only painter while individual backgrounds are off. Clear
# what the pre-4.5 version of this script ran: an awww instance and slice
# watcher left over would otherwise sit in the same layer as the shell's.
paint() {
  local value=false
  span_on && value=true
  omarchy-shell -q background setSpan "$value" >/dev/null 2>&1
  if ! individual_on && [[ ! -e /tmp/hypr-bg-locked ]]; then
    pkill -f "background-span.sh watch" 2>/dev/null
    pkill -x awww-daemon 2>/dev/null
    pkill -x swaybg 2>/dev/null
    omarchy-shell -q background setExternal false >/dev/null 2>&1
  fi
  return 0
}

case "${1:-toggle}" in
  on)  mkdir -p "$(dirname "$STATE_FILE")"; touch "$STATE_FILE" ;;
  off) rm -f "$STATE_FILE" ;;
  toggle)
    if span_on; then rm -f "$STATE_FILE"; else mkdir -p "$(dirname "$STATE_FILE")"; touch "$STATE_FILE"; fi
    ;;
  paint) paint; exit 0 ;;
  *) echo "Usage: $0 [toggle|on|off|paint]"; exit 1 ;;
esac

paint
if span_on; then mode="Spanned across displays"; else mode="Per display"; fi
if individual_on; then
  notify-send "Background span" "$mode (takes effect when individual backgrounds are off)" -t 3000
else
  notify-send "Background span" "$mode" -t 3000
fi
