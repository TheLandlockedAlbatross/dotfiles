#!/bin/bash

# tla.clipboard capture guard. The shell's clipboard watchers run this in place
# of the stock capture.sh, with the same arguments and the copy on stdin.
#
# It decides before anything reads the copy. When the copy is guarded it exits
# without touching stdin: no byte of the payload is read, nothing is written,
# no temp file and no history entry exist. Otherwise it execs the stock
# capture.sh from the installed Omarchy, which then reads and records the copy
# exactly as it would on a stock system.
#
# Guarded when:
#   - wl-paste reports anything but data (sensitive, nil, clear), or the offer
#     lists x-kde-passwordManagerHint (listing types reads no data), or
#   - the focused window's class or initialClass is in guarded-classes.conf
#     (default Bitwarden), or
#   - the focused window cannot be determined: fail closed, this copy is not
#     recorded.

set -o pipefail

here=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")
stock="${OMARCHY_PATH:-/usr/share/omarchy}/shell/plugins/clipboard/capture.sh"
conf="${TLA_CLIPBOARD_GUARD_CONF:-$here/guarded-classes.conf}"

# Watch mode sets CLIPBOARD_STATE. Only "data" has a copy to record; nil and
# clear have none, sensitive is a password, and an unknown future value is
# treated the safe way. Unset is the shell's one-off snapshot at startup.
[[ -n ${CLIPBOARD_STATE+x} && ${CLIPBOARD_STATE} != data ]] && exit 0

types=$(timeout 2s wl-paste --list-types </dev/null 2>/dev/null || true)
grep -qx 'x-kde-passwordManagerHint' <<<"$types" && exit 0

guarded=()
if [[ -r $conf ]]; then
  while IFS= read -r line; do
    line=${line%%#*}
    line=$(tr -d '[:space:]' <<<"$line")
    [[ -n $line ]] && guarded+=("${line,,}")
  done <"$conf"
else
  guarded=(bitwarden)
fi

window=$(timeout 2s hyprctl activewindow -j </dev/null 2>/dev/null) || exit 0
classes=$(jq -r '((.class // "") + "\n" + (.initialClass // "")) | ascii_downcase' <<<"$window" 2>/dev/null) || exit 0

while IFS= read -r class; do
  [[ -z $class ]] && continue
  for g in "${guarded[@]}"; do
    [[ $class == "$g" ]] && exit 0
  done
done <<<"$classes"

if [[ ! -x $stock ]]; then
  echo "tla.clipboard: stock capture.sh not found at $stock; copy not recorded" >&2
  exit 0
fi
exec "$stock" "$@"
