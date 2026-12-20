#!/bin/bash
# JSON for the bar: the level of this bar's display (WAYBAR_OUTPUT_NAME) or,
# without it, the focused one. "kind" is backlight, ddc or none; a display with
# no brightness control says so instead of showing another display's level.
source "$(dirname "$0")/brightness-lib.sh"

mon=$(target_monitor)
if [[ -z "$mon" ]] || ! conn_dir "$mon" >/dev/null; then
  echo '{"text": "", "class": "hidden", "kind": "gone"}'
  exit 0
fi

b=$(read_brightness "$mon")
if [[ ! "$b" =~ ^[0-9]+$ ]]; then
  printf '{"text": "\U000F00E0 --", "class": "disabled", "kind": "none", "mon": "%s", "tooltip": "No brightness control on %s (no backlight and no DDC/CI reply)"}\n' "$mon" "$mon"
  exit 0
fi

# On the internal panel, when the backlight is at its floor and we've dimmed
# further via gamma, show the gamma level (moon icon) instead.
if is_internal "$mon" && (( b == 0 )); then
  g=$(gamma_get)
  if (( g < 100 )); then
    echo "{\"text\": \"󰖔 ${g}%\", \"tooltip\": \"Sub-floor dim (gamma, all displays) on ${mon}: ${g}%\", \"kind\": \"backlight\", \"mon\": \"${mon}\", \"value\": 0, \"max\": ${INTERNAL_MAX}}"
    exit 0
  fi
fi

max=100 kind=ddc
is_internal "$mon" && max=$INTERNAL_MAX kind=backlight
echo "{\"text\": \"$(brightness_icon "$b") ${b}%\", \"tooltip\": \"Brightness on ${mon}: ${b}%\", \"kind\": \"${kind}\", \"mon\": \"${mon}\", \"value\": ${b}, \"max\": ${max}}"
