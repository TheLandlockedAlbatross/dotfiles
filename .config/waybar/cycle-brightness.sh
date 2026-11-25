#!/bin/bash
# Cycle brightness on focused display clamped at 0/100; clicks move 10 and land on the nearest multiple of 5.
source "$(dirname "$0")/brightness-lib.sh"

mon=$(target_monitor)
step="${1:--10}"

# Internal panel: dim through the backlight, then gamma below the hardware floor.
if is_internal "$mon"; then
  internal_dim "$step"
  show_dim_osd "$mon"
  exit 0
fi

brightness=$(read_brightness "$mon")
[[ -z "$brightness" ]] && exit 0

abs=${step#-}

if (( abs >= 10 )); then
  # Move a full step, then land on the nearest multiple of 5 (83 -10 -> 75).
  next=$(( brightness + step ))
  (( next > 0 )) && next=$(( (next + 2) / 5 * 5 ))
else
  next=$(( brightness + step ))
fi

# Stop at the ends instead of wrapping around.
if (( next < 0 )); then
  next=0
elif (( next > 100 )); then
  next=100
fi

set_brightness "$mon" "$next" >/dev/null
show_osd "$mon" "$next"
