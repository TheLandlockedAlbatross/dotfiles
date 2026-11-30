#!/usr/bin/env bash
# Install the chat-sudo root helper and its sudoers rule.
#   sudo ~/.config/chat-sudo/install.sh                 in a terminal: shows the
#                                                       diff and asks y/N
#   csudo ~/.config/chat-sudo/install.sh --sha256 HEX   no terminal (an armed
#                                                       chat): installs only if
#                                                       the helper source's
#                                                       sha256 is HEX, the hash
#                                                       of what the caller reviewed.
#                                                       From inside a new-style
#                                                       grant it runs as its own
#                                                       unit (that grant ends);
#                                                       see journalctl -u
#                                                       chat-sudo-install-*
# arm keeps asking for the password; only run and disarm are passwordless, and
# run checks for itself that the caller is an armed chat. Each grant is a
# transient systemd unit (chatsudo-<pid>.service in chatsudo.slice) the helper
# starts itself, so nothing else needs installing.
#
# The helper source lives in a user-writable directory, so it is first copied
# somewhere only root can write, and everything after that (diff, hash, install)
# uses the copy: the file cannot change between being checked and installed.
# Every grant is ended before the helper is replaced; if that fails, or a grant
# is still there afterwards, nothing is installed.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "run with sudo (or csudo from an armed chat)" >&2; exit 1; }
user=${SUDO_USER:?run through sudo or csudo, not as root directly}
here=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
helper=/usr/local/libexec/chat-sudo
rule=/etc/sudoers.d/90-chat-sudo

want=""
detached=0
while (( $# )); do
  case $1 in
    --sha256) want=${2:-}; shift 2 || { echo "--sha256 needs a value" >&2; exit 2; } ;;
    --detached) detached=1; shift ;;
    *) echo "usage: install.sh [--sha256 HEX]" >&2; exit 2 ;;
  esac
done
[[ -z $want || $want =~ ^[0-9a-f]{64}$ ]] || { echo "--sha256 wants 64 lowercase hex digits" >&2; exit 2; }

in_grant() { grep -q '/chatsudo\.slice/' /proc/self/cgroup; }

# Run from inside a grant (csudo), ending that grant would kill this script
# halfway. Re-run it as its own transient unit, outside every grant, and wait.
# Its output goes to that unit's journal, not back through the caller: the
# caller is in the grant this install ends, so it may be killed first.
if (( detached )); then
  # Only valid as that unit: started by systemd, outside every grant.
  if [[ -z ${INVOCATION_ID:-} ]] || in_grant; then
    echo "--detached is only for the unit install.sh starts itself" >&2
    exit 2
  fi
  trap '' PIPE
elif in_grant; then
  [[ -n $want ]] || { echo "run from an armed chat: pass --sha256 of the reviewed helper source" >&2; exit 2; }
  unit=chat-sudo-install-$(date +%s)
  echo "installing as $unit, outside this grant; this grant will end. Result: journalctl -u $unit"
  exec systemd-run --quiet --wait --collect --service-type=exec --unit="$unit" \
    --setenv=SUDO_USER="$user" --description="chat-sudo install" \
    -- "$here/install.sh" --detached --sha256 "$want"
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
install -m 600 -o root -g root "$here/chat-sudo-root" "$work/chat-sudo-root"
got=$(sha256sum "$work/chat-sudo-root" | cut -d' ' -f1)

if [[ -n $want ]]; then
  if [[ $got != "$want" ]]; then
    echo "helper source sha256 is $got, not the reviewed $want: nothing installed" >&2
    exit 1
  fi
  echo "helper source matches the reviewed sha256 $want"
elif [[ -e $helper ]] && cmp -s "$helper" "$work/chat-sudo-root"; then
  echo "$helper is already this version (sha256 $got)"
else
  # A new or changed helper needs a person to look at it: a terminal (diff,
  # or on a first install the source's hash, then y/N) or --sha256.
  [[ -t 0 ]] || { echo "run from a terminal to review the helper, or pass --sha256 of the reviewed source" >&2; exit 1; }
  if [[ -e $helper ]]; then
    diff -u "$helper" "$work/chat-sudo-root" || true
  else
    echo "no helper installed yet; the source to install is $here/chat-sudo-root"
  fi
  read -r -p "Install this as $helper (sha256 $got)? [y/N] " answer
  [[ $answer == [yY] ]] || { echo "not installed" >&2; exit 1; }
fi

install -d -m 755 -o root -g root /usr/local/libexec
# End every grant first, with the helper that made it, so none outlives the
# switch: the new helper only honours grants backed by its own systemd unit.
if [[ -x $helper ]]; then
  if ! SUDO_UID=$(id -u "$user") "$helper" disarm; then
    echo "ending the existing grants failed: nothing installed" >&2
    exit 1
  fi
  shopt -s nullglob
  left=(/run/chat-sudo/*.json)
  if (( ${#left[@]} )); then
    echo "grants are still there after disarm (${left[*]}): nothing installed" >&2
    exit 1
  fi
  echo "Root processes started under grants of the old helper are not tracked; to look for strays:"
  echo "  journalctl -t chat-sudo --since today | grep 'run for'; ps -u root -o pid,lstart,args --sort=start_time | tail -20"
fi
install -m 755 -o root -g root "$work/chat-sudo-root" "$helper"

tmp=$work/sudoers
cat > "$tmp" <<EOF
# chat-sudo: passwordless only for the self-checking run and disarm verbs.
$user ALL=(root) NOPASSWD: $helper run *, $helper disarm, $helper disarm *
EOF
visudo -cf "$tmp" >/dev/null
install -m 440 -o root -g root "$tmp" "$rule"
visudo -c >/dev/null

echo "installed $helper (sha256 $got) and $rule for $user"
