#!/usr/bin/env bash
# Super+/ (up) and Super+Alt+/ (down): step the focused monitor's scale and
# save it, so the same display comes back at that scale.
#
# Replaces omarchy-hyprland-monitor-scaling, which applies the scale with
# `hyprctl eval` (Lua config only) and does nothing on this hyprlang setup.
#
# Where the scale is saved:
#   - monitors.conf itself when git does not track it normally (untracked, or
#     skip-worktree as on Claudius). The display's line keeps its mode,
#     position and extra options; only the scale field changes.
#   - otherwise (monitors.conf tracked as shared config, as on Hamlet) the
#     untracked conf.d/50-monitor-scale.conf, which hyprland.conf sources after
#     monitors.conf. It holds a copy of the display's line with the new scale,
#     under the same identifier, so it replaces the monitors.conf rule.
# The display's line is its desc: line if there is one (desc = Hyprland's own
# monitor description), else its connector-name line; with neither, a desc:
# line is added.
#
# Each write also refreshes the file's Lua twin in lua-port/ (hypr_lua_twin.py), so a
# Hyprland 0.57 Lua session starts with the same scale; live apply goes through hyprq.
#
# Optional overrides for tests: MONITOR_SCALE_MONITORS_JSON (instead of
# `hyprctl monitors -j`), MONITOR_SCALE_DRY_RUN=1 (no hyprctl, no notify, no Lua twin).
set -euo pipefail

hypr="$HOME/.config/hypr"
conf="$hypr/monitors.conf"
overlay="$hypr/conf.d/50-monitor-scale.conf"
scales=(1 1.25 1.5 1.6 2 2.5 3)
dry=${MONITOR_SCALE_DRY_RUN:-0}

say() { (( dry )) && { echo "notify: $*"; return; }; notify-send -t 1500 "Scale" "$*"; }

mon=$(if [[ -n ${MONITOR_SCALE_MONITORS_JSON:-} ]]; then printf '%s' "$MONITOR_SCALE_MONITORS_JSON"; else hyprctl monitors -j; fi \
  | jq -c '.[] | select(.focused)')
[[ -n $mon ]] || exit 0
name=$(jq -r .name <<<"$mon")
desc=$(jq -r .description <<<"$mon")
w=$(jq -r .width <<<"$mon"); h=$(jq -r .height <<<"$mon")
cur=$(jq -r .scale <<<"$mon")

# Next/previous preset that Hyprland accepts (whole logical pixels, 1/120 steps).
new=$(awk -v cur="$cur" -v dir="${1:-up}" -v w="$w" -v h="$h" -v list="${scales[*]}" '
  function gcd(a,b,t){while(b){t=a%b;a=b;b=t}return a}
  function ok(s,  g,k){g=gcd(w*120,h*120);k=int(s*120+0.5);return (g%k==0)}
  BEGIN{
    n=split(list,p," ")
    if(dir=="up"){for(i=1;i<=n;i++) if(p[i]>cur+0.001 && ok(p[i])){print p[i];exit}; print cur}
    else{for(i=n;i>=1;i--) if(p[i]<cur-0.001 && ok(p[i])){print p[i];exit}; print cur}
  }')

[[ $new == "$cur" ]] && { say "$name stays at $cur"; exit 0; }

# Does git track monitors.conf as ordinary shared content? (H = tracked, no
# skip-worktree; S = skip-worktree; empty = untracked or no repo.)
direct=true
if [[ $(git -C "$HOME" ls-files -v -- "$conf" 2>/dev/null | cut -c1) == H ]]; then
  direct=false
fi

# find_line <file>: "<lineno>\t<identifier>\t<rest after it>\t<comment>" of
# the last line for this display, desc: preferred over the connector name.
# Whitespace around `monitor`, `=` and the commas is free; comments skipped.
find_line() {
  [[ -f $1 ]] || return 0
  awk -v desc="desc:$desc" -v name="$name" '
    function trim(s){ sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    /^[ \t]*monitor[ \t]*=/ {
      body = $0; sub(/^[ \t]*monitor[ \t]*=[ \t]*/, "", body)
      cm = ""; if (match(body, /[ \t]*#.*$/)) { cm = substr(body, RSTART); body = substr(body, 1, RSTART - 1) }
      c = index(body, ","); if (!c) next
      id = trim(substr(body, 1, c - 1)); rest = substr(body, c + 1)
      if (id == desc) { d = NR "\t" id "\t" rest "\t" cm }
      else if (id == name) { n = NR "\t" id "\t" rest "\t" cm }
    }
    END { if (d != "") print d; else if (n != "") print n }' "$1"
}

# set_scale <rest>: replace field 3 of "<mode>, <pos>, <scale>[, extra...]".
set_scale() {
  awk -v rest="$1" -v s="$new" 'BEGIN{
    n = split(rest, f, ",")
    if (n < 3) { print ""; exit }
    out = ""
    for (i = 1; i <= n; i++) {
      v = f[i]; gsub(/^[ \t]+|[ \t]+$/, "", v)
      if (i == 3) v = s
      out = out (i > 1 ? ", " : "") v
    }
    print out }'
}

# write_atomic <file> <content>: temp file beside it, then rename.
write_atomic() {
  local tmp
  tmp=$(mktemp "$1.XXXXXX")
  printf '%s\n' "$2" > "$tmp"
  mv -f "$tmp" "$1"
}

found=""
$direct || found=$(find_line "$overlay")
[[ -n $found ]] || found=$(find_line "$conf")

if [[ -n $found ]]; then
  IFS=$'\t' read -r lineno id rest comment <<<"$found"
  rest=$(set_scale "$rest")
else
  id="desc:$desc"; lineno=""; comment=""
  rest="$(jq -r '"\(.width)x\(.height)@\(.refreshRate)"' <<<"$mon"), auto, $new"
fi
[[ -n $rest ]] || { say "$name: its monitors.conf line has no scale field; nothing saved"; exit 1; }
line="monitor = $id, $rest"
$direct && [[ -n $lineno ]] && line+=$comment

if $direct; then
  target=$conf
  before=$(cat "$conf" 2>/dev/null || true)
  if [[ -n $lineno ]]; then
    after=$(awk -v n="$lineno" -v l="$line" 'NR == n { print l; next } { print }' <<<"$before")
  else
    after=$(printf '%s\n%s' "$before" "$line")
  fi
else
  target=$overlay
  before=$(cat "$overlay" 2>/dev/null || true)
  # Drop this identifier's old line(s), keep the rest, append the new one.
  after=$(awk -v id="$id" '
    function trim(s){ sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    /^[ \t]*monitor[ \t]*=/ {
      body = $0; sub(/^[ \t]*monitor[ \t]*=[ \t]*/, "", body)
      c = index(body, ","); if (c && trim(substr(body, 1, c - 1)) == id) next
    }
    { print }' <<<"$before")
  [[ -n $after ]] || after="# Per-display scales from Super+/ (monitor-scale.sh). Untracked; overrides monitors.conf."
  after=$(printf '%s\n%s' "$after" "$line")
fi

if [[ $after != "$before" ]]; then
  mkdir -p "$(dirname "$target")"
  write_atomic "$target" "$after" || true
fi
# The Lua twin of the file (lua-port/monitors.lua or lua-port/conf.d/50-monitor-scale.lua) for a
# Hyprland 0.57 Lua session, which ignores the .conf; skipped when there is no lua-port, and in a
# dry run (tests), which must not touch any lua-port. A failed twin is logged by the helper to
# ${XDG_STATE_HOME:-~/.local/state}/hypr-lua-twin.log.
if (( ! dry )); then
  python3 "$(dirname "$(realpath "$0")")/hypr_lua_twin.py" "$target" || true
fi
# Saved = the file now holds the line (also true when it already did).
saved=false
grep -qxF -- "$line" "$target" 2>/dev/null && saved=true

# Apply the line live under the connector name (keeps mode, position, extras).
if (( ! dry )); then
  hyprq keyword monitor "$name, $rest" >/dev/null
fi

if $saved; then
  say "$name: $cur → $new (saved to ${target#"$hypr"/})"
else
  say "$name: $cur → $new (not saved)"
fi
