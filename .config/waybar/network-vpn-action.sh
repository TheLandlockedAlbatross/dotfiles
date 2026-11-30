#!/bin/bash
# Click/scroll actions for the waybar network widget's VPN overlay.
# Usage: network-vpn-action.sh <toggle|next|prev>
# All actions are no-ops while the overlay is hidden (incognito).

source "$HOME/.config/hypr/scripts/vpn-lib.sh"

[[ -f "$VPN_INCOGNITO_FILE" ]] && exit 0

case "${1:-toggle}" in
toggle)
    if vpn_is_connected; then
        vpn_disconnect
    else
        "$HOME/.config/hypr/scripts/vpn-cycle.sh" next
    fi
    ;;
next|prev)
    "$HOME/.config/hypr/scripts/vpn-cycle.sh" "$1"
    ;;
esac
