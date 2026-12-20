#!/bin/bash
# Step brightness on this bar's display (WAYBAR_OUTPUT_NAME) or the focused
# display; clicks move 10 and land on the nearest multiple of 5, clamped at 0/100. A
# display that is gone or has no brightness control is left alone.
source "$(dirname "$0")/brightness-lib.sh"

mon=$(target_monitor)
step="${1:--10}"
[[ -n "$mon" ]] || exit 0

# Internal panel: dim through the backlight, then gamma below the hardware floor.
if is_internal "$mon"; then
  conn_dir "$mon" >/dev/null || exit 0
  internal_dim "$step" || exit 0
  show_dim_osd "$mon"
  exit 0
fi

next=$(adjust_brightness "$mon" "$step") || exit 0
show_osd "$mon" "$next"
