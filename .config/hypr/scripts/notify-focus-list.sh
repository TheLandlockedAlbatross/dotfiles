#!/bin/bash

# Show all windows currently tagged for notify-focus auto-focus,
# in an omarchy-style notification popup.

source "$HOME/.config/hypr/scripts/notify-focus-lib.sh"
nf_init
nf_prune

count=$(jq length "$NF_STATE_FILE")

if [[ "$count" -eq 0 ]]; then
  nf_toast 󰄰 "Auto-focus" "No tagged windows"
  exit 0
fi

# Live titles from Hyprland (the stored one is from when the window was tagged).
body=$(jq -r --argjson c "$(hyprctl clients -j)" 'map(. as $t
  | ($c | map(select(.address == $t.address)) | first) as $w
  | (if (.tier // 1) == 2 then "󰂚" else "󱐋" end)
    + "  " + ((($w.title // "") | if . != "" then . else ($t.title // $t.class) end) | .[0:48])
    + "  ·  " + (($w.workspace.id // $w.workspace.name // "?") | tostring)) | join("\n")' "$NF_STATE_FILE")

nf_toast 󱐋 "Auto-focus: $count tagged" "$body"
