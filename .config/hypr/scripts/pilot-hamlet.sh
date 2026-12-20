#!/bin/bash
# Pilot Hamlet from this laptop: a Moonlight stream of Hamlet's Sunshine host (its HDMI-A-1 monitor),
# kept in the special workspace "hamlet". Bound to SUPER CTRL ALT + P with the p flag, so it works
# while the stream holds the keyboard.
#   no stream yet     -> check Hamlet answers, start the stream and show it
#   stream running    -> show or hide the special workspace; hiding hands keyboard and pointer back
#                        to this laptop while the stream keeps running
# Quit the stream with Moonlight's Ctrl+Alt+Shift+Q. On Hamlet itself, or without Moonlight, it only
# says so. Settings (env overrides): PILOT_HAMLET_HOST, _FPS, _BITRATE (kbps), _CODEC.
# PILOT_HAMLET_SILENT=1 starts the stream without showing it (for tests).

HOST="${PILOT_HAMLET_HOST:-hamlet}"  # the tailnet short name, so the laptop finds it anywhere
WS=hamlet
LOG="${XDG_STATE_HOME:-$HOME/.local/state}/pilot-hamlet/moonlight.log"
LOCK="${XDG_RUNTIME_DIR:-/tmp}/pilot-hamlet.lock"

say() {
  if command -v omarchy-notification-send >/dev/null; then
    omarchy-notification-send -g 󰍹 "Pilot Hamlet" "$1"
  else
    notify-send "Pilot Hamlet" "$1"
  fi
}

stream_window() {  # address of the Moonlight stream window ("<host> - Moonlight"), if any
  hyprctl clients -j | jq -r '[.[] | select(.class == "com.moonlight_stream.Moonlight" and (.title | test(" - Moonlight$")))][0].address // empty'
}

if [ "$(uname -n | tr '[:upper:]' '[:lower:]')" = hamlet ]; then
  say "This is Hamlet. Run it on the laptop."
  exit 0
fi
if ! command -v moonlight >/dev/null; then
  say "Moonlight is not installed here (package moonlight-qt)."
  exit 1
fi

exec 9>"$LOCK"
flock -n 9 || exit 0  # a start is already under way

addr=$(stream_window)
if [ -n "$addr" ]; then
  ws=$(hyprctl clients -j | jq -r --arg a "$addr" '.[] | select(.address == $a) | .workspace.name')
  if [ "$ws" = "special:$WS" ]; then
    hyprq dispatch togglespecialworkspace "$WS" >/dev/null
  else
    hyprq dispatch focuswindow "address:$addr" >/dev/null
  fi
  exit 0
fi

# Sunshine answers /serverinfo on its HTTP port; anything else means Hamlet (or the tailnet) is down.
if ! timeout 4 curl -fs -o /dev/null "http://$HOST:47989/serverinfo"; then
  say "Hamlet does not answer at $HOST (asleep, offline, or Tailscale is down)."
  exit 1
fi

mkdir -p "$(dirname "$LOG")"
# 2560x1440 is HDMI-A-1's own size (the 16:10 panel shows thin bars above and below). AV1 decodes in
# hardware here through Vulkan video (RADV); LIBVA_DRIVER_NAME is set to Hamlet's nvidia in the shared
# envs.conf, so it is corrected for this process. Absolute mouse: the pointer follows this laptop's
# pointer onto the streamed monitor (Hamlet's udev calibration maps it there), no grab needed.
args=(stream "$HOST" Desktop
  --resolution 2560x1440 --fps "${PILOT_HAMLET_FPS:-120}" --bitrate "${PILOT_HAMLET_BITRATE:-50000}"
  --video-codec "${PILOT_HAMLET_CODEC:-AV1}" --video-decoder hardware --no-yuv444 --no-hdr
  --display-mode fullscreen --capture-system-keys fullscreen --absolute-mouse
  --audio-config stereo --no-audio-on-host --no-mute-on-focus-loss
  --no-quit-after --no-frame-pacing --no-game-optimization --keep-awake)
printf -v cmd '%q ' env LIBVA_DRIVER_NAME=radeonsi moonlight "${args[@]}"
{ echo; echo "=== $(date '+%F %T') start"; } >>"$LOG"

# A new window joins the focused window group, and the workspace rule then carries the whole group
# into special:hamlet. Auto-grouping is off only until the stream window has mapped (or the wait
# ends), then back to what it was.
# 0.56 reports this option as .int, 0.57 (where it is a boolean) as .bool.
auto_group=$(hyprctl getoption group:auto_group -j | jq -r 'if has("bool") then (if .bool then 1 else 0 end) else (.int // 1) end')
restore_group() { hyprq keyword group:auto_group "$auto_group" >/dev/null; }
trap restore_group EXIT
hyprq keyword group:auto_group 0 >/dev/null

# exec keeps the shell's pid on Moonlight, so the workspace rule finds its window.
hyprq dispatch exec "[workspace special:$WS silent] exec $cmd >>$(printf %q "$LOG") 2>&1" >/dev/null

for _ in $(seq 1 60); do  # up to 15 s for the stream window
  sleep 0.25
  addr=$(stream_window)
  [ -n "$addr" ] && break
done
restore_group
trap - EXIT
if [ -z "$addr" ]; then
  if pgrep -x moonlight >/dev/null; then
    say "Still connecting to Hamlet. Press the key again once the stream is up."
  else
    say "The stream did not start. Log: $LOG"
  fi
  exit 1
fi
ws=$(hyprctl clients -j | jq -r --arg a "$addr" '.[] | select(.address == $a) | .workspace.name')
[ "$ws" = "special:$WS" ] || hyprq dispatch movetoworkspacesilent "special:$WS,address:$addr" >/dev/null
[ -n "$PILOT_HAMLET_SILENT" ] || hyprq dispatch togglespecialworkspace "$WS" >/dev/null
