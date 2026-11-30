#!/bin/bash

# Cycle the notify-focus state of the currently focused window:
#   untagged  ->  Tier 1 (auto-switch)  ->  Tier 2 (clickable alert)  ->  untagged
# The manager dropdown (SUPER SHIFT H) can set any state directly.

source "$HOME/.config/hypr/scripts/notify-focus-lib.sh"
nf_init

window=$(hyprctl activewindow -j)
address=$(jq -r '.address' <<<"$window")
pid=$(jq -r '.pid' <<<"$window")
class=$(jq -r '.class' <<<"$window")
title=$(jq -r '.title' <<<"$window")

if [[ -z "$address" || "$address" == "null" ]]; then
  nf_toast 󰄰 "Auto-focus" "No focused window"
  exit 1
fi

label="${title:0:60}"
[[ -z "$label" ]] && label="$class"

case "$(nf_tier "$address")" in
"")
  # untagged -> Tier 1
  nf_tag "$address" "$pid" "$class" "$title" 1
  nf_toast 󱐋 "Auto-focus: switch to window" "$label"
  ;;
1)
  # Tier 1 -> Tier 2
  nf_tag "$address" "$pid" "$class" "$title" 2
  nf_toast 󰂚 "Auto-focus: alert only" "$label"
  ;;
*)
  # Tier 2 -> untagged
  nf_untag "$address"
  nf_toast 󰄰 "Auto-focus off" "$label"
  ;;
esac
