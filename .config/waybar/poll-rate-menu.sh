#!/bin/bash
STATE_FILE="/tmp/waybar-poll-rate"
# Same steps as poll-rate.sh. The bar widget has its own panel now; this walker menu is the fallback.
read -ra STEPS <<< "$("$HOME/.config/waybar/poll-rate.sh" steps)"

"$HOME/.config/waybar/poll-rate.sh" value >/dev/null   # creates the state file if missing
current_idx=$(cat "$STATE_FILE" 2>/dev/null || echo 0)
current_val=${STEPS[$current_idx]}

# Build menu with current value marked
menu=""
for i in "${!STEPS[@]}"; do
  v="${STEPS[$i]}"
  if [ "$i" -eq "$current_idx" ]; then
    menu+="► ${v}s\n"
  else
    menu+="  ${v}s\n"
  fi
done

choice=$(echo -e "$menu" | walker --dmenu -p "Poll rate (current: ${current_val}s)")
[ -z "$choice" ] && exit 0

# Extract the number from the choice
val=$(echo "$choice" | sed 's/[^0-9.]//g')

# Find matching index
for i in "${!STEPS[@]}"; do
  if [ "${STEPS[$i]}" = "$val" ]; then
    echo "$i" > "$STATE_FILE"

    # Nudge the omarchy-shell bar widgets to pick up the new cadence
    omarchy-shell -q tla.poll-rate refresh
    omarchy-shell -q tla.vpn refresh
    break
  fi
done
