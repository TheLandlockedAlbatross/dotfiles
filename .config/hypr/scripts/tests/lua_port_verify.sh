#!/bin/bash
# Run --verify-config of Hyprland 0.57.2 binaries against a Lua port tree, without touching the
# desktop: always with -c, always with a throwaway HOME and XDG_RUNTIME_DIR, nothing executed by the
# config (exec-once only registers hyprland.start hooks, which never fire in verify mode).
#
# usage: lua_port_verify.sh PORT_TREE [variant]
#   variant: copy (default)  entry = $FAKEHOME/.config/hypr/lua-port/hyprland.lua
#            symlink         entry = $FAKEHOME/.config/hypr/hyprland.lua -> lua-port/hyprland.lua (install layout)
#            copied          entry = a copy of hyprland.lua at $FAKEHOME/.config/hypr/hyprland.lua
#            bare            like symlink, but every optional per-machine module removed
# Environment:
#   HYPR057_PKGS   folder with the extracted packages and their libpath files (x-hyprland-0.57.2-2/,
#                  o-hyprland-0.57.2-12.1/, libpath.txt, libpath-omarchy.txt);
#                  default /home/tla/.cache/omarchy-upgrade-prep/scratch-hypr
#   VERIFY_WORK    where the fake HOMEs go (default ${XDG_CACHE_HOME:-$HOME/.cache}/hypr-lua-port-verify)
#   VERIFY_OMARCHY_PATH  passed to Hyprland as OMARCHY_PATH (default: unset, so /usr/share/omarchy)
# Exit 0 when every binary says "config ok".
set -u
TREE=$(realpath "$1")
VARIANT=${2:-copy}
P=${HYPR057_PKGS:-/home/tla/.cache/omarchy-upgrade-prep/scratch-hypr}
W=${VERIFY_WORK:-${XDG_CACHE_HOME:-$HOME/.cache}/hypr-lua-port-verify}
FH=$W/fakehome-$VARIANT
rm -rf "$FH"
mkdir -p "$FH/.config/hypr" "$FH/run" "$FH/.local/state/omarchy/toggles/hypr"
chmod 700 "$FH/run"
cp -a "$TREE" "$FH/.config/hypr/lua-port"
# same toggle files the live machine has
cp -a "${XDG_STATE_HOME:-$HOME/.local/state}"/omarchy/toggles/hypr/*.lua "$FH/.local/state/omarchy/toggles/hypr/" 2>/dev/null
case $VARIANT in
  copy) ENTRY=$FH/.config/hypr/lua-port/hyprland.lua ;;
  symlink) ln -s lua-port/hyprland.lua "$FH/.config/hypr/hyprland.lua"; ENTRY=$FH/.config/hypr/hyprland.lua ;;
  copied) cp "$FH/.config/hypr/lua-port/hyprland.lua" "$FH/.config/hypr/hyprland.lua"; ENTRY=$FH/.config/hypr/hyprland.lua ;;
  bare)
    ln -s lua-port/hyprland.lua "$FH/.config/hypr/hyprland.lua"; ENTRY=$FH/.config/hypr/hyprland.lua
    rm -rf "$FH/.config/hypr/lua-port/conf.d" "$FH/.config/hypr/lua-port/monitors.lua" \
      "$FH/.config/hypr/lua-port/"{ffx,droid,stockpanel}-windows.lua "$FH/.local/state/omarchy/toggles"
    ;;
  *) echo "unknown variant $VARIANT" >&2; exit 2 ;;
esac
extra=()
[[ -n ${VERIFY_OMARCHY_PATH:-} ]] && extra=(OMARCHY_PATH="$VERIFY_OMARCHY_PATH")
touch "$FH/run/.stamp"
rc=0
for b in x-hyprland-0.57.2-2:libpath.txt o-hyprland-0.57.2-12.1:libpath-omarchy.txt; do
  pkg=${b%%:*}; lp=$(cat "$P/${b##*:}")
  out=$(env -i PATH=/usr/bin HOME="$FH" XDG_RUNTIME_DIR="$FH/run" LD_LIBRARY_PATH="$lp" "${extra[@]}" \
    timeout 60 "$P/pkgs/$pkg/usr/bin/Hyprland" --verify-config -c "$ENTRY" 2>&1)
  echo "== $pkg ($VARIANT): exit $?"
  printf '%s\n' "$out" | sed -n '/Config parsing result/,$p'
  printf '%s\n' "$out" | grep -q 'config ok' || rc=1
done
# nothing may appear in the fake HOME besides what we put there (no generated hyprland.lua etc.)
find "$FH" -newer "$FH/run/.stamp" -type f -not -path "$FH/run/*" | grep -v "/lua-port/\|/toggles/" | sed 's/^/new file: /'
exit $rc
