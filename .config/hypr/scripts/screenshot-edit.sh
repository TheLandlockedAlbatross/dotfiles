#!/bin/bash
# Quiet screenshot. Print and Super+Shift+S run this with no argument (smart
# selection); a mode can be passed: smart|region|windows|fullscreen.
#
#   1. Capture with whatever this Omarchy ships: omasnap (4.5) or the stock
#      omarchy-capture-screenshot (4.0.x, which keeps its screen freeze and
#      hardware-cursor handling). Neither opens a preview or an editor here.
#   2. Keep the PNG in a private folder under /tmp and copy it to the clipboard.
#   3. Show one toast: "Screenshot copied", where it was saved, and a thumbnail.
#      Clicking the toast (or Super+Alt+comma, which invokes the last toast)
#      opens the screenshot in the editor. Where omarchy-notification-send
#      takes --action buttons (4.5), the toast also has "Save to Pictures".
#
# The toast calls this script back with a subcommand:
#   screenshot-edit.sh edit <file>   open <file> in the editor
#   screenshot-edit.sh keep <file>   copy <file> into the Pictures folder
#
# The /tmp folder is /tmp/screenshots-<uid>, mode 700. Every capture deletes
# screenshots there older than two days, and /tmp is a tmpfs, so a reboot
# empties it too.

set -u

self=$(readlink -f "$0")
shot_dir="/tmp/screenshots-$UID"
keep_minutes=$((2 * 24 * 60))

toast() { omarchy-notification-send "$@" >/dev/null 2>&1 || true; }

# The editor that exists at run time: $OMARCHY_SCREENSHOT_EDITOR when it names
# an installed program, else omasnap (4.5), tensaku-edit (4.0.x), then satty.
editor_cmd() {
  local e=${OMARCHY_SCREENSHOT_EDITOR:-}
  if [[ -n $e ]] && command -v "$e" >/dev/null; then
    printf '%s\n' "$e"
  elif command -v omasnap >/dev/null; then
    printf '%s\n' omasnap
  elif command -v tensaku-edit >/dev/null; then
    printf '%s\n' tensaku-edit
  elif command -v satty >/dev/null; then
    printf '%s\n' satty --filename
  fi
}

pictures_dir() {
  [[ -f ~/.config/user-dirs.dirs ]] && source ~/.config/user-dirs.dirs
  printf '%s\n' "${XDG_PICTURES_DIR:-$HOME/Pictures}"
}

case "${1:-}" in
  edit)
    file=${2:-}
    if [[ ! -f $file ]]; then
      toast -g 󰋩 "Screenshot is gone" "It was cleared from $shot_dir"
      exit 1
    fi
    mapfile -t editor < <(editor_cmd)
    if ((${#editor[@]} == 0)); then
      toast -g 󰋩 "No screenshot editor installed" "Looked for omasnap, tensaku-edit and satty"
      exit 1
    fi
    exec "${editor[@]}" "$file"
    ;;
  keep)
    file=${2:-}
    if [[ ! -f $file ]]; then
      toast -g 󰋩 "Screenshot is gone" "It was cleared from $shot_dir"
      exit 1
    fi
    dest_dir=$(pictures_dir)
    mkdir -p "$dest_dir"
    dest="$dest_dir/$(basename "$file")"
    if [[ -e $dest ]]; then
      toast -g 󰋩 "Screenshot already saved" "$dest"
    elif install -m 644 "$file" "$dest"; then
      toast -g 󰋩 "Screenshot saved" "$dest"
    fi
    exit
    ;;
esac

mode="${1:-smart}"

# Private folder: create it 700, and refuse one that is a symlink or belongs to
# someone else.
mkdir -p -m 700 "$shot_dir" 2>/dev/null
if [[ -L $shot_dir || ! -d $shot_dir || ! -O $shot_dir ]]; then
  toast -g 󰋩 "Screenshot not taken" "$shot_dir is not a private folder"
  exit 1
fi
chmod 700 "$shot_dir"
find "$shot_dir" -mindepth 1 -maxdepth 1 -mmin +"$keep_minutes" -exec rm -rf {} + 2>/dev/null

# Each capture writes into its own empty subfolder, so the one PNG found there
# is this capture's, whatever name the capture tool gave it.
work=$(mktemp -d "$shot_dir/capture-XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT

if command -v omasnap >/dev/null; then
  # --save is omasnap's quick output: no preview, no editor, no toast of its own.
  OMASNAP_SCREENSHOT_DIR="$work" omasnap "$mode" --save >/dev/null 2>&1
else
  # "save" mode: grim to disk only; the stock script's own clipboard copy and
  # toast belong to its "slurp" mode, which is not used here.
  OMARCHY_SCREENSHOT_DIR="$work" omarchy-capture-screenshot "$mode" save >/dev/null 2>&1
fi

captured=$(find "$work" -maxdepth 1 -type f -name '*.png' -printf '%T@ %p\n' | sort -n | tail -n1 | cut -d' ' -f2-)
[[ -n $captured && -s $captured ]] || exit 0   # nothing saved = selection cancelled

# Unique final name: timestamp plus a random suffix, so two captures in the same
# second never overwrite each other.
file=$(mktemp "$shot_dir/screenshot-$(date +%Y-%m-%d_%H-%M-%S)-XXXX.png") || exit 1
mv -f "$captured" "$file"
chmod 600 "$file"

wl-copy --type image/png <"$file"

# The 4.0.x shell shows a thumbnail only for a file:// URI (a bare path comes
# through empty); 4.5 takes either. The name holds no characters needing escapes.
thumb="file://$file"

# 4.5's omarchy-notification-send takes --action buttons (the first is also the
# card click); 4.0.x takes a single --exec click command.
if grep -q -- '--action' "$(command -v omarchy-notification-send)" 2>/dev/null; then
  toast -g 󰋩 --image "$thumb" "Screenshot copied to clipboard" "$file · click to edit" \
    --action Edit "$self" edit \
    --action "Save to Pictures" "$self" keep \
    --with "$file"
else
  toast -g 󰋩 --image "$thumb" "Screenshot copied to clipboard" "$file · click to edit" \
    --exec "$self" edit "$file"
fi
