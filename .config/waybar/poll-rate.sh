#!/bin/bash
STATE_FILE="/tmp/waybar-poll-rate"
# 0.1 to 1 in steps of 0.05, then to 10 in steps of 0.5, then to 60 in tens.
# The bar widget's panel slides over this list; its dial runs from 0.1 to 60.
STEPS=(0.1 0.15 0.2 0.25 0.3 0.35 0.4 0.45 0.5 0.55 0.6 0.65 0.7 0.75 0.8 0.85 0.9 0.95 1 1.5 2 2.5 3 3.5 4 4.5 5 5.5 6 6.5 7 7.5 8 8.5 9 9.5 10 20 30 40 50 60)
DEFAULT_IDX=18  # = 1

# set VALUE: store the step with that value and tell the bar widgets.
if [[ "$1" == "set" ]]; then
  for i in "${!STEPS[@]}"; do
    if [[ "${STEPS[$i]}" == "$2" ]]; then
      echo "$i" > "$STATE_FILE"
      omarchy-shell -q tla.poll-rate refresh
      omarchy-shell -q tla.vpn refresh
      exit 0
    fi
  done
  echo "poll-rate: no step $2 (steps: ${STEPS[*]})" >&2
  exit 2
fi
# steps: the values on offer, one line.
if [[ "$1" == "steps" ]]; then
  echo "${STEPS[*]}"
  exit 0
fi

[ -f "$STATE_FILE" ] || echo "$DEFAULT_IDX" > "$STATE_FILE"

idx=$(cat "$STATE_FILE")
[[ "$idx" =~ ^[0-9]+$ ]] && (( idx < ${#STEPS[@]} )) || idx=$DEFAULT_IDX
val=${STEPS[$idx]}

# Plain value for the omarchy-shell bar widgets (tla.poll-rate / tla.vpn)
if [[ "$1" == "value" ]]; then
  echo "$val"
  exit 0
fi

printf '{"text": "󰓅 %s", "tooltip": "Poll rate in seconds of waybar items"}\n' "$val"
