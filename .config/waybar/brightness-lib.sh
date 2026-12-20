#!/bin/bash
# Per-display brightness helpers. Source this file.
# The built-in panel (whichever output the kernel backlight belongs to) goes
# through brightnessctl; every other display goes through ddcutil over DDC/CI.
#
# Display -> DDC bus comes from ddcutil detect, which names each bus's DRM
# connector. It is cached per connector but only trusted while that connector
# still shows the same EDID and connector id and the bus device is the same
# kernel object (sysfs inode), so a replug, a monitor moved to another port or
# a renumbered bus forces a fresh detect. (The connector's sysfs "ddc" link is
# no use: on amdgpu it points at the legacy i2c pins, while DDC over DP and
# USB-C runs on the AUX bus; nvidia has no link at all.)
# A display that has neither a backlight nor DDC/CI reports no control, and the
# callers then leave it alone instead of acting on some other display.

CACHE_DIR="${XDG_RUNTIME_DIR:-/tmp}/tla-brightness"
mkdir -p "$CACHE_DIR"

# Sub-floor dimming for the internal panel.
# The backlight bottoms out at brightnessctl 0% but the panel LED still
# emits light. Below that floor we keep dimming via hyprsunset's gamma (a flat
# output multiplier) so the screen can go darker than the hardware allows.
# hyprsunset gamma applies to every output at once, so it is only lowered while
# the internal panel is the sole active display (see internal_dim).
GAMMA_MIN=0           # allow a fully black (but powered) screen; keybind recovers it
GAMMA_SCROLL_STEP=5   # gamma points per scroll tick
GAMMA_CLICK_STEP=10   # gamma points per click
GAMMA_STATE="$CACHE_DIR/edp-gamma"   # our source of truth for the dim level

DDC_VALUE_TTL=10      # seconds a read DDC value is trusted (other tools, monitor buttons)
DDC_NONE_TTL=30       # seconds a display without DDC/CI is not probed again

# Highest backlight percentage the internal panel is driven to. 100 unless this
# machine says otherwise in brightness-local.sh (untracked, per machine), which
# is where hardware quirks belong, e.g. a panel that misbehaves at the top end.
INTERNAL_MAX=100
[[ -r "${BASH_SOURCE[0]%/*}/brightness-local.sh" ]] && source "${BASH_SOURCE[0]%/*}/brightness-local.sh"

# Name of the built-in panel's output and its backlight device, found rather
# than assumed: the kernel backlight device hangs off its DRM connector
# (.../card1/card1-eDP-1), so the connector's name minus the card prefix is the
# monitor name Hyprland uses. Empty on a machine with no backlight (a desktop),
# where every display is DDC.
INTERNAL_MON=""
INTERNAL_DEV=""
for _bl in /sys/class/backlight/*/device; do
  [[ -e "$_bl" ]] || continue
  _conn=$(realpath "$_bl" 2>/dev/null)
  _conn="${_conn##*/}"
  if [[ "$_conn" =~ ^card[0-9]+-(.+)$ ]]; then
    INTERNAL_MON="${BASH_REMATCH[1]}"
    _bl="${_bl%/device}"
    INTERNAL_DEV="${_bl##*/}"
    break
  fi
done
# Some backlights (acpi_video, vendor ones) hang off a PCI or platform device
# instead of a connector; fall back to the first connected laptop-panel output.
if [[ -z "$INTERNAL_MON" && -n "$(ls -A /sys/class/backlight 2>/dev/null)" ]]; then
  INTERNAL_DEV=$(omarchy-hw-display 2>/dev/null)
  for _conn in /sys/class/drm/card*-eDP-* /sys/class/drm/card*-LVDS-* /sys/class/drm/card*-DSI-*; do
    [[ -e "$_conn/status" && "$(< "$_conn/status")" == connected ]] || continue
    _conn="${_conn##*/}"
    INTERNAL_MON="${_conn#card*-}"
    break
  done
fi
unset _bl _conn

# is_internal <monitor> — true for the built-in panel.
is_internal() { [[ -n "$INTERNAL_MON" && "$1" == "$INTERNAL_MON" ]]; }

backlight_get() {
  brightnessctl ${INTERNAL_DEV:+-d "$INTERNAL_DEV"} -m 2>/dev/null | cut -d, -f4 | tr -d '%'
}
backlight_set() {
  brightnessctl ${INTERNAL_DEV:+-d "$INTERNAL_DEV"} set "$1%" >/dev/null
}

# brightness_icon <0-100> -> one of three sun glyphs (low / medium / high).
brightness_icon() {
  if (( $1 < 34 )); then printf '\U000F00DE'
  elif (( $1 < 67 )); then printf '\U000F00DF'
  else printf '\U000F00E0'
  fi
}

# hyprsunset applies gamma asynchronously, so reading it straight back races
# under rapid input. Track the level in a state file instead; seed from
# hyprsunset (or 100) the first time.
gamma_get() {
  if [[ -s "$GAMMA_STATE" ]]; then
    cat "$GAMMA_STATE"
    return
  fi
  local g
  g=$(hyprctl hyprsunset gamma 2>/dev/null)
  [[ "$g" =~ ^[0-9]+$ ]] || g=100
  echo "$g" > "$GAMMA_STATE"
  echo "$g"
}

gamma_set() {
  local g="$1"
  (( g < GAMMA_MIN )) && g=$GAMMA_MIN
  (( g > 100 )) && g=100
  hyprctl hyprsunset gamma "$g" >/dev/null 2>&1
  echo "$g" > "$GAMMA_STATE"
  echo "$g"
}

# True when some display other than the internal panel is lit, i.e. a global
# gamma change would dim it too.
other_displays_active() {
  hyprctl monitors -j 2>/dev/null | jq -e --arg i "$INTERNAL_MON" \
    'any(.[]; .name != $i and .disabled != true and .dpmsStatus != false)' >/dev/null
}

focused_monitor() {
  hyprctl monitors -j 2>/dev/null | jq -r '.[] | select(.focused == true).name'
}

# The bar's own output (WAYBAR_OUTPUT_NAME, set per bar by waybar and by the
# tla.brightness widget) or, for keybinds, the focused monitor. Empty when
# there is none; callers then do nothing rather than guess.
target_monitor() {
  if [[ -n "$WAYBAR_OUTPUT_NAME" ]]; then
    echo "$WAYBAR_OUTPUT_NAME"
  else
    focused_monitor
  fi
}

# conn_dir <monitor> -> /sys/class/drm/cardN-<monitor> when it is connected.
conn_dir() {
  local c
  for c in /sys/class/drm/card*-"$1"; do
    [[ -r "$c/status" && "$(< "$c/status")" == connected ]] || continue
    echo "$c"
    return 0
  done
  return 1
}

# Fingerprint of what is plugged into a connector: its EDID (make, model,
# serial) plus the connector id. Changes when a different monitor lands there.
conn_id() {
  local c="$1" e
  e=$(cksum < "$c/edid" 2>/dev/null | cut -d' ' -f1)
  local cid=""
  read -r cid 2>/dev/null < "$c/connector_id"
  echo "${e:-noedid}.${cid}"
}

# Identity of an i2c bus device: a removed and recreated adapter gets a new
# sysfs inode even when it reuses the number.
bus_stamp() { stat -L -c %i "/sys/bus/i2c/devices/i2c-$1" 2>/dev/null; }

_ddc_detect_bus() {
  local mon="$1"
  # One detect at a time; two bars polling at once would otherwise both probe.
  flock -w 8 9 || return 1
  ddcutil --skip-ddc-checks detect --brief 2>/dev/null | awk -v monitor="$mon" '
    /I2C bus:/ { bus = $NF; sub(/^.*\/i2c-/, "", bus) }
    /DRM[ _]connector:/ {
      c = $NF; sub(/^card[0-9]+-/, "", c)
      if (c == monitor && bus ~ /^[0-9]+$/) { print bus; exit }
      bus = ""
    }'
} 9>"$CACHE_DIR/detect.lock"

# ddc_bus_for <monitor> -> i2c bus number, or failure when the display is gone
# or has no DDC/CI.
ddc_bus_for() {
  local mon="$1" c id bus now cf cbus cid cstamp cts
  c=$(conn_dir "$mon") || return 1
  id=$(conn_id "$c")
  now=$(date +%s)

  # Known not to answer DDC (no DDC/CI, a TV): skip probing for a while.
  if read -r cid cts 2>/dev/null < "$CACHE_DIR/none-$mon"; then
    [[ "$cid" == "$id" ]] && (( now - cts < DDC_NONE_TTL )) && return 1
    rm -f "$CACHE_DIR/none-$mon"
  fi

  cf="$CACHE_DIR/bus-$mon"
  if read -r cbus cid cstamp 2>/dev/null < "$cf" \
     && [[ "$cid" == "$id" && -n "$cstamp" && "$(bus_stamp "$cbus")" == "$cstamp" ]]; then
    echo "$cbus"
    return 0
  fi
  rm -f "$cf"
  bus=$(_ddc_detect_bus "$mon")
  if [[ "$bus" =~ ^[0-9]+$ ]]; then
    echo "$bus $id $(bus_stamp "$bus")" > "$cf"
    echo "$bus"
    return 0
  fi
  ddc_mark_none "$mon"
  return 1
}

ddc_mark_none() {
  local c
  c=$(conn_dir "$1") || return
  echo "$(conn_id "$c") $(date +%s)" > "$CACHE_DIR/none-$1"
  rm -f "$CACHE_DIR/bus-$1" "$CACHE_DIR/val-$1"
}

# _ddc_read <monitor> -> "<percent> <raw max> <bus>" (cached DDC_VALUE_TTL s).
_ddc_read() {
  local mon="$1" bus c id now vf pct max vbus vid ts out cur
  bus=$(ddc_bus_for "$mon") || return 1
  c=$(conn_dir "$mon") || return 1
  id=$(conn_id "$c")
  now=$(date +%s)
  vf="$CACHE_DIR/val-$mon"
  if read -r pct max vbus vid ts 2>/dev/null < "$vf" \
     && [[ "$vbus" == "$bus" && "$vid" == "$id" ]] && (( now - ts < DDC_VALUE_TTL )); then
    echo "$pct $max $bus"
    return 0
  fi
  out=$(ddcutil --bus "$bus" --skip-ddc-checks getvcp 10 --brief 2>/dev/null)
  read -r _ _ _ cur max <<< "$out"
  if [[ ! "$cur" =~ ^[0-9]+$ || ! "$max" =~ ^[0-9]+$ ]] || (( max == 0 )); then
    ddc_mark_none "$mon"
    return 1
  fi
  pct=$(( (cur * 100 + max / 2) / max ))
  echo "$pct $max $bus $id $now" > "$vf"
  echo "$pct $max $bus"
}

# brightness_kind <monitor> -> "backlight", "ddc" or nothing (no brightness control).
brightness_kind() {
  local mon="$1"
  if is_internal "$mon"; then
    conn_dir "$mon" >/dev/null && echo backlight
  elif _ddc_read "$mon" >/dev/null; then
    echo ddc
  fi
}

# read_brightness <monitor> -> integer 0-100 on stdout, or nothing.
read_brightness() {
  local mon="$1" v
  [[ -n "$mon" ]] || return 1
  if is_internal "$mon"; then
    backlight_get
    return
  fi
  v=$(_ddc_read "$mon") || return 1
  echo "${v%% *}"
}

# Writes to one bus coalesce: every caller records the level it wants, and
# whoever holds the bus lock keeps sending the latest wanted level until it
# stops changing. Key repeat or fast scrolling never queues a backlog of slow
# ddcutil calls, and the last request always wins.
_ddc_apply() {
  local mon="$1" bus="$2" max="$3" want applied raw
  local wf="$CACHE_DIR/want-$bus" af="$CACHE_DIR/applied-$bus"
  while :; do
    (
      flock -n 9 || exit 3
      # A new burst always sends at least once: the display may have been
      # changed from its own buttons since our last write.
      rm -f "$af"
      while :; do
        want=$(< "$wf")
        applied=$(cat "$af" 2>/dev/null)
        [[ "$want" == "$applied" ]] && exit 0
        raw=$(( (want * max + 50) / 100 ))
        if ! ddcutil --bus "$bus" --skip-ddc-checks --noverify setvcp 10 "$raw" >/dev/null 2>&1; then
          rm -f "$af" "$CACHE_DIR/val-$mon" "$CACHE_DIR/bus-$mon"
          exit 1
        fi
        echo "$want" > "$af"
      done
    ) 9>"$CACHE_DIR/set-$bus.lock"
    case $? in
      3) return 0 ;;   # another caller holds the bus; it will send our level
      1) return 1 ;;
    esac
    # Released; a request that arrived while we held the lock but after our
    # last check would otherwise be stranded.
    [[ "$(< "$wf")" == "$(cat "$af" 2>/dev/null)" ]] && return 0
  done
}

# _ddc_stage <monitor> <value> -> "<bus> <max>": records the wanted level and
# shows it to readers at once; _ddc_apply then sends it.
_ddc_stage() {
  local mon="$1" val="$2" v pct max bus c
  v=$(_ddc_read "$mon") || return 1
  read -r pct max bus <<< "$v"
  c=$(conn_dir "$mon") || return 1
  echo "$val" > "$CACHE_DIR/want-$bus"
  echo "$val $max $bus $(conn_id "$c") $(date +%s)" > "$CACHE_DIR/val-$mon"
  echo "$bus $max"
}

# set_brightness <monitor> <value 0-100> -> the level set, or failure.
set_brightness() {
  local mon="$1" val="$2" staged
  [[ -n "$mon" ]] || return 1
  (( val < 0 )) && val=0
  (( val > 100 )) && val=100
  if is_internal "$mon"; then
    conn_dir "$mon" >/dev/null || return 1
    (( val > INTERNAL_MAX )) && val=$INTERNAL_MAX
    backlight_set "$val"
  else
    staged=$(_ddc_stage "$mon" "$val") || return 1
    _ddc_apply "$mon" $staged || return 1
  fi
  echo "$val"
}

# adjust_brightness <monitor> <signed delta> -> the new level (external
# displays; the internal panel goes through internal_dim). Read, step and
# record happen under one lock so concurrent calls (key repeat) each count.
# |delta| >= 10 is a click: it lands on the nearest multiple of 5 (83 -10 -> 75).
adjust_brightness() {
  local mon="$1" delta="${2#+}" cur next staged
  [[ -n "$mon" ]] || return 1
  staged=$( (
    flock -w 3 8 || exit 1
    cur=$(read_brightness "$mon")
    [[ "$cur" =~ ^[0-9]+$ ]] || exit 1
    next=$(( cur + delta ))
    (( (delta >= 10 || delta <= -10) && next > 0 )) && next=$(( (next + 2) / 5 * 5 ))
    (( next < 0 )) && next=0
    (( next > 100 )) && next=100
    s=$(_ddc_stage "$mon" "$next") || exit 1
    echo "$next $s"
  ) 8>"$CACHE_DIR/adjust.lock" ) || return 1
  read -r next staged <<< "$staged"
  _ddc_apply "$mon" ${staged} || return 1
  echo "$next"
}

# Combined dim control for the internal panel: backlight first, then gamma below the floor.
# Invariant: gamma is only reduced when backlight == 0, and is restored to 100
# before backlight rises again, so the two never fight. gamma is global, so it
# is only reduced while no other display is lit. Sets OSD_KIND/OSD_VAL.
# Usage: internal_dim <signed-delta>   (e.g. +1/-1 for scroll, +10/-10 for click)
internal_dim() {
  local delta="${1#+}"
  local bl g gstep
  bl=$(backlight_get)
  [[ "$bl" =~ ^[0-9]+$ ]] || return 1
  g=$(gamma_get)

  # Coarser gamma move for clicks (|delta|>=10) than for scroll ticks.
  if (( delta <= -10 || delta >= 10 )); then
    gstep=$GAMMA_CLICK_STEP
  else
    gstep=$GAMMA_SCROLL_STEP
  fi

  if (( delta < 0 )); then
    if (( bl > 0 )); then
      local nb=$(( bl + delta ))
      # Clicks (|delta|>=10) land on the nearest multiple of 5.
      (( delta <= -10 && nb > 0 )) && nb=$(( (nb + 2) / 5 * 5 ))
      (( nb < 0 )) && nb=0
      backlight_set "$nb"
      OSD_KIND=backlight OSD_VAL=$nb
    elif other_displays_active; then
      OSD_KIND=backlight OSD_VAL=0
    else
      OSD_VAL=$(gamma_set "$(( g - gstep ))")
      OSD_KIND=gamma
    fi
  else
    if (( g < 100 )); then
      OSD_VAL=$(gamma_set "$(( g + gstep ))")
      OSD_KIND=gamma
    else
      local nb=$(( bl + delta ))
      # Clicks (|delta|>=10) land on the nearest multiple of 5.
      (( delta >= 10 )) && nb=$(( (nb + 2) / 5 * 5 ))
      (( nb > INTERNAL_MAX )) && nb=$INTERNAL_MAX
      backlight_set "$nb"
      OSD_KIND=backlight OSD_VAL=$nb
    fi
  fi
}

# Show the OSD for whatever internal_dim just changed (backlight or gamma).
show_dim_osd() {
  local mon="$1"
  [[ -n "$BRIGHTNESS_NO_OSD" ]] && return 0
  if [[ "$OSD_KIND" == "gamma" ]]; then
    local progress
    progress=$(awk "BEGIN { printf \"%.2f\", $OSD_VAL / 100 }")
    swayosd-client --monitor "$mon" \
      --custom-icon "weather-clear-night-symbolic" \
      --custom-progress "$progress" \
      --custom-progress-text "${OSD_VAL}% ☾" >/dev/null 2>&1
  else
    show_osd "$mon" "$OSD_VAL"
  fi
}

show_osd() {
  local mon="$1" val="$2"
  [[ -n "$BRIGHTNESS_NO_OSD" ]] && return 0
  local progress
  progress=$(awk "BEGIN { printf \"%.2f\", $val / 100 }")
  swayosd-client --monitor "$mon" \
    --custom-icon "display-brightness-symbolic" \
    --custom-progress "$progress" \
    --custom-progress-text "${val}%" >/dev/null 2>&1
}
