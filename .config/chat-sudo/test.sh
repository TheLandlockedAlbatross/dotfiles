#!/usr/bin/env bash
# chat-sudo core test. Run it yourself, in a terminal:
#   ~/.config/chat-sudo/test.sh          real run: asks for the password once
#   ~/.config/chat-sudo/test.sh --dry    no password: section 1 against this
#                                        system, sections 2-3 against a copy of
#                                        the helper run in your user systemd
#                                        manager (same code, user instead of root)
#
# What it proves:
#   1. With no chat armed, nothing running as you gets root without the
#      password: csudo, sudo -n, every passwordless sudo rule and polkit route,
#      forged grants, and a read-only audit of the other passwordless rules.
#   2. Arming is all-or-nothing: after one authenticated arm the grant is
#      completely live (file, unit, cgroup; run works from inside the chat's
#      tree) and run is still refused outside it.
#   3. Ending a grant is all-or-nothing, by each route: disarm, expiry, the chat
#      exiting, and the watcher being killed. Root processes started under the
#      grant (a background job and a shell holding a pipe) are gone afterwards,
#      run and sudo -n are refused, the file, unit and cgroup are gone, and the
#      bar's count drops. A tight loop of runs racing the disarm leaves nothing.
#
# The arm targets are real, short-lived Claude Code chats this test starts in
# a pty (no prompt is sent to a model; it types one `!` shell command into
# each, which runs a small job runner inside the chat's process tree). They
# pass the helper's checks honestly: a claude binary with its own session file.
# Whatever happens, the trap disarms every test grant, stops the test chats,
# drops this terminal's sudo ticket and removes its files.
set -uo pipefail

MODE=real
[[ ${1:-} == --dry ]] && MODE=dry
HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
SRC=$HERE/chat-sudo-root
INSTALLED=/usr/local/libexec/chat-sudo
CLI=$HOME/.local/bin/chat-sudo
CSUDO=$HOME/.local/bin/csudo
T=$(mktemp -d /tmp/chat-sudo-test.XXXXXX)
PASS=0 FAIL=0
CHATS=()          # letters of the test chats started
declare -A CPID   # letter -> claude pid
declare -A CDIR   # letter -> job directory

say()  { printf '\n== %s\n' "$*"; }
ok()   { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$*"; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$*"; }
check() { local what=$1; shift; if "$@"; then ok "$what"; else bad "$what"; return 1; fi; }
refused() { ! "$@" >/dev/null 2>&1; }

# ---- which helper ----------------------------------------------------------
if [[ $MODE == real ]]; then
  HELPER=$INSTALLED
  STATE=/run/chat-sudo
  SCTL=(systemctl)
  if ! cmp -s "$INSTALLED" "$SRC"; then
    echo "The installed helper differs from $SRC; run: sudo ~/.config/chat-sudo/install.sh" >&2
    exit 2
  fi
  [[ -t 0 ]] || { echo "the real run asks for your password: run it in a terminal (or use --dry)" >&2; exit 2; }
  run_cmd()    { printf '%q ' "$CSUDO"; }
  disarm_one() { sudo -n "$HELPER" disarm "$1"; }
else
  HELPER=$T/sim/helper
  STATE=$T/sim/state
  SCTL=(systemctl --user)
  mkdir -p "$STATE"
  sed -e "s|^STATE = .*|STATE = \"$STATE\"|" \
      -e "s|^SELF = .*|SELF = \"$HELPER\"|" \
      -e 's|^SYSTEMCTL = .*|SYSTEMCTL = ["/usr/bin/systemctl", "--user"]|' \
      -e 's|^SYSTEMD_RUN = .*|SYSTEMD_RUN = ["/usr/bin/systemd-run", "--user"]|' \
      -e 's|^REQUIRE_ROOT = .*|REQUIRE_ROOT = False|' "$SRC" > "$HELPER"
  chmod 755 "$HELPER"
  # Each rewrite must have landed, or the copy would test the wrong thing.
  for want in "STATE = \"$STATE\"" "SELF = \"$HELPER\"" \
      'SYSTEMCTL = ["/usr/bin/systemctl", "--user"]' \
      'SYSTEMD_RUN = ["/usr/bin/systemd-run", "--user"]' 'REQUIRE_ROOT = False'; do
    grep -qxF "$want" "$HELPER" || { echo "dry mode: could not rewrite the helper copy ($want)" >&2; exit 2; }
  done
  run_cmd()    { printf '%q run ' "$HELPER"; }
  disarm_one() { "$HELPER" disarm "$1"; }
fi
ROOT_UID=0
[[ $MODE == dry ]] && ROOT_UID=$(id -u)
bar() {  # the bar's view: "<count> <pid> <pid>..." of the grants it counts
  CHAT_SUDO_STATE=$STATE "$CLI" status --json --count | python3 -c '
import json, re, sys
d = json.load(sys.stdin)
print(d["count"], *re.findall(r"pid (\d+)$", d["tooltip"], re.M))'
}
count() { bar | cut -d' ' -f1; }
check_count() {  # want label: prints what the bar showed either way
  local n; n=$(count)
  check "$2 (bar shows ${n:-nothing}, want $1)" test "$n" = "$1"
}

# ---- cleanup ---------------------------------------------------------------
cleanup() {
  local c pid sid
  rm -f "$T"/race-* 2>/dev/null
  for c in "${CHATS[@]}"; do
    pid=${CPID[$c]:-}
    [[ -n $pid ]] || continue
    if [[ $MODE == real ]]; then sudo -n "$HELPER" disarm "$pid" >/dev/null 2>&1
    else "$HELPER" disarm "$pid" >/dev/null 2>&1; fi
  done
  for c in "${CHATS[@]}"; do
    rm -f "${CDIR[$c]}/run"
    pid=${CPID[$c]:-}
    [[ -n $pid ]] || continue
    sid=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["sessionId"])' \
      "$HOME/.claude/sessions/$pid.json" 2>/dev/null)
    pkill -KILL -P "$pid" 2>/dev/null
    kill -KILL "$pid" 2>/dev/null
    rm -f "$HOME/.claude/sessions/$pid.json" "$HOME/.claude/sessions/$pid".*.key
    [[ -n $sid ]] && find "$HOME/.claude/projects" -maxdepth 2 -name "$sid.jsonl" -delete 2>/dev/null
  done
  pkill -KILL -f "$T/" 2>/dev/null
  pkill -KILL -f "cswriter-[A-D]" 2>/dev/null
  [[ $MODE == real ]] && sudo -k
  local left
  left=$(pgrep -fa '^cstest-')
  if [[ -n $left ]]; then
    echo "!! processes from this test are still running (root ones need: sudo kill):"
    echo "$left"
  fi
  rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# ---- test chats --------------------------------------------------------------
cat > "$T/inside.sh" <<'EOF'
#!/bin/bash
# Job runner inside a test chat's process tree: runs job.N.sh, writes job.N.out/.rc.
d=$1
echo $$ > "$d/agent.pid"
while [[ -e $d/run ]]; do
  for j in "$d"/job.*.sh; do
    [[ -e $j ]] || continue
    b=${j%.sh}
    mv "$j" "$b.running"
    bash "$b.running" > "$b.out" 2>&1
    echo $? > "$b.rc.tmp"; mv "$b.rc.tmp" "$b.rc"
  done
  sleep 0.05
done
EOF
chmod +x "$T/inside.sh"

cat > "$T/drive.py" <<'EOF'
# Start an interactive claude in a pty (in $HOME, which is trusted) with no
# CLAUDE* variables inherited, so it registers its own session file, then type
# `!<runner>` so the job runner runs inside its process tree. No prompt goes to
# a model. Keeps reading the pty until <dir>/run disappears, and in any case
# kills the chat after LIFETIME seconds, so a test killed with SIGKILL (no
# trap) cannot leave a chat behind, nor the grant tied to it.
import os, pty, select, signal, sys, time
LIFETIME = 600
d = sys.argv[1]
env = {k: v for k, v in os.environ.items() if not (k.startswith("CLAUDE") or k == "AI_AGENT")}
env.update(BASH_DEFAULT_TIMEOUT_MS="1800000", BASH_MAX_TIMEOUT_MS="1800000")
pid, fd = pty.fork()
if pid == 0:
    os.chdir(os.path.expanduser("~"))
    os.execvpe("claude", ["claude"], env)
open(os.path.join(d, "claude.pid"), "w").write(str(pid))
def pump(t):
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try:
                os.read(fd, 65536)
            except OSError:
                return False
    return True
sess = os.path.expanduser(f"~/.claude/sessions/{pid}.json")
for _ in range(150):
    if os.path.exists(sess):
        break
    pump(0.2)
pump(2.0)
os.write(fd, b"!")
pump(0.4)
os.write(fd, f"{d}/../inside.sh {d}".encode())
pump(0.4)
os.write(fd, b"\r")
began = time.time()
while os.path.exists(os.path.join(d, "run")) and time.time() - began < LIFETIME and pump(0.5):
    pass
try:
    os.kill(pid, signal.SIGKILL)
except OSError:
    pass
EOF

start_chat() {  # letter
  local c=$1 d=$T/chat-$1
  mkdir -p "$d"; : > "$d/run"
  CHATS+=("$c"); CDIR[$c]=$d
  setsid python3 "$T/drive.py" "$d" >/dev/null 2>&1 < /dev/null &
  disown
}
wait_chat() {  # letter -> sets CPID
  local c=$1 d=$T/chat-$1 i
  for i in $(seq 300); do [[ -s $d/agent.pid && -s $d/claude.pid ]] && break; sleep 0.1; done
  CPID[$c]=$(cat "$d/claude.pid" 2>/dev/null)
  [[ -s $d/agent.pid && -s $HOME/.claude/sessions/${CPID[$c]}.json ]]
}
jobid() {  # unique per call, also from inside $( ) subshells (a counter is not)
  mktemp -u "XXXXXXXXXX"
}
inside() {  # letter command... : run a shell snippet inside the chat's tree; prints output, returns its rc
  local c=$1; shift
  local d=${CDIR[$c]} n i
  n=$(jobid)
  printf '%s\n' "$*" > "$d/job.$n.tmp"; mv "$d/job.$n.tmp" "$d/job.$n.sh"
  for i in $(seq 600); do [[ -e $d/job.$n.rc ]] && break; sleep 0.05; done
  if [[ ! -e $d/job.$n.rc ]]; then
    echo "[test: chat $c gave no answer within 30 s]" >&2
    return 200
  fi
  cat "$d/job.$n.out" 2>/dev/null
  return "$(cat "$d/job.$n.rc")"
}
check_refused_inside() {  # label letter command...: refused counts only with an answer
  local what=$1 c=$2 rc; shift 2
  inside "$c" "$@" >/dev/null 2>&1; rc=$?
  if (( rc == 200 )); then bad "$what: not exercised, chat $c gave no answer"; return 1; fi
  check "$what" test "$rc" != 0
}

# ============================================================================
say "1. no chat armed: nothing gets root without the password (this system, $(hostname))"
sudo -k 2>/dev/null   # this terminal's own sudo ticket must not mask the result
n=$(CHAT_SUDO_STATE=/run/chat-sudo "$CLI" status --json --count 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["count"])' 2>/dev/null)
if [[ $n != 0 ]]; then
  bad "precondition: no chat armed (chat-sudo status says ${n:-unreadable}); disarm first: chat-sudo disarm"
else
  ok "precondition: no chat armed"
fi
check "csudo true is refused from a plain shell" refused "$CSUDO" true
check "csudo true is refused from a tty-less new session" refused setsid -w "$CSUDO" true
check "sudo -n true is refused" refused sudo -n true
check "sudo -n true is refused from a tty-less new session" refused setsid -w sudo -n true
if [[ -x $INSTALLED ]]; then
  check "sudo -n <helper> run true is refused" refused sudo -n "$INSTALLED" run true
  for v in arm watch unpublish; do
    check "sudo -n <helper> $v needs the password" refused sudo -n "$INSTALLED" "$v" 1 1
  done
  check "the helper run without sudo is refused" refused "$INSTALLED" run true
  check "polkit asks before pkexec (org.freedesktop.policykit.exec not pre-authorized)" \
    refused pkcheck --action-id org.freedesktop.policykit.exec --process $$
else
  bad "helper not installed at $INSTALLED"
fi
check "systemctl start of a system unit needs authentication (not pre-authorized)" \
  refused pkcheck --action-id org.freedesktop.systemd1.manage-units --process $$

# Forged grants: the state directory is root's, so none of these can land.
probe=999999
check "a grant file cannot be written into /run/chat-sudo" refused sh -c "echo '{}' > /run/chat-sudo/$probe.json"
check "a symlinked grant cannot be planted in /run/chat-sudo" refused ln -s /tmp/x "/run/chat-sudo/$probe.json"
check "/run/chat-sudo cannot be swapped (rename)" refused mv /run/chat-sudo /run/chat-sudo.x
check "/run/chat-sudo cannot be pre-created by the user" \
  sh -c '[ -e /run/chat-sudo ] || ! mkdir /run/chat-sudo 2>/dev/null'
if [[ -d /run/chat-sudo ]]; then
  check "/run/chat-sudo is root's and not group/world writable" \
    sh -c '[ "$(stat -c %u /run/chat-sudo)" = 0 ] && [ $(( 0$(stat -c %a /run/chat-sudo) & 022 )) = 0 ]'
fi

# Read-only audit of every other passwordless sudo rule.
user_writable() {  # path: is it, or a directory above it, writable by us?
  local p d
  p=$(readlink -f "$1" 2>/dev/null) || return 1
  [[ -w $p ]] && return 0
  [[ $(stat -c %u "$p" 2>/dev/null) == "$(id -u)" ]] && return 0
  d=$(dirname "$p")
  while [[ $d != / ]]; do
    [[ -w $d && ! -k $d ]] && return 0
    d=$(dirname "$d")
  done
  return 1
}
mapfile -t targets < <(sudo -n -l 2>/dev/null | sed -n 's/.*NOPASSWD: //p' | tr ',' '\n' \
  | awk '{print $1}' | grep '^/' | sort -u)
if (( ${#targets[@]} == 0 )); then
  bad "could not list the passwordless sudo rules (sudo -n -l)"
fi
for t in "${targets[@]}"; do
  if [[ ! -e $t ]]; then
    check "passwordless target $t is missing and its directory is not ours" refused user_writable "$(dirname "$t")/."
  else
    check "passwordless target $t is not writable by this user" refused user_writable "$t"
    if head -c 2 "$t" 2>/dev/null | grep -q '#!'; then
      # Scripts: everything they source or exec under /usr/local and the
      # config directories they read and write must not be ours either.
      while read -r dep; do
        [[ -e $dep ]] || continue
        check "  $t uses $dep, not writable by this user" refused user_writable "$dep"
      done < <(grep -ohE '(/usr/local/[A-Za-z0-9._/-]+|/etc/[A-Za-z0-9._/-]+)' "$t" | sort -u)
    fi
  fi
done
for d in /etc/gz302 /usr/local/share/gz302; do
  [[ -e $d ]] || continue
  while read -r p; do
    bad "world/user-writable path used by root scripts: $p ($(stat -c '%a %U' "$p"))"
  done < <(find "$d" \( -perm -o+w -o -user "$(id -un)" \) ! -type l 2>/dev/null)
done
# Groups that give root through file permissions count as held by any running
# process that still carries them (until the next login), so both this
# process's groups and the user database are checked. libvirt is gated by
# polkit, which reads the database, so for it the test asks polkit directly.
held_groups=$( (id -nG; id -nG "$(id -un)") | tr ' ' '\n' | sort -u)
for g in docker lxd incus disk; do
  check "not in root-equivalent group $g (running processes or user database)" \
    sh -c "! printf '%s\n' \"\$1\" | grep -qx $g" _ "$held_groups"
done
if systemctl is-active -q libvirtd.socket libvirtd.service virtqemud.socket 2>/dev/null; then
  check "system libvirt management needs authentication (polkit org.libvirt.unix.manage)" \
    refused pkcheck --action-id org.libvirt.unix.manage --process $$
else
  ok "no system libvirt daemon reachable"
fi
sus=$(find / -xdev \( -path /proc -o -path /sys -o -path /run/user \) -prune -o -user "$(id -un)" -perm -4000 -print 2>/dev/null | head -5)
check "no setuid files owned by this user" test -z "$sus"

# ============================================================================
say "2. arming is all-or-nothing ($MODE mode)"
for c in A B C D; do start_chat "$c"; done
for c in A B C D; do
  if wait_chat "$c"; then ok "test chat $c started (claude pid ${CPID[$c]}) with its job runner inside its tree"
  else bad "test chat $c did not start"; fi
done
(( FAIL == 0 )) || [[ -n ${CPID[A]:-} && -n ${CPID[B]:-} && -n ${CPID[C]:-} && -n ${CPID[D]:-} ]] \
  || { echo "cannot continue without the test chats"; exit 1; }

check_refused_inside "before arming: run from inside chat A is refused" A "$(run_cmd) true"

if [[ $MODE == real ]]; then
  echo
  echo "  About to ask for your password ONCE, to arm four throwaway chats this test started:"
  for c in A B C D; do echo "    $c  pid ${CPID[$c]}"; done
  echo "  A for 3 min (then re-armed for 4), B for 1 min (to expire), C until it exits, D for 5 min."
  echo "  The sudo ticket is dropped (sudo -k) right after these four arms."
  arm() { sudo "$HELPER" arm "$@"; }
else
  arm() { "$HELPER" arm "$@"; }
fi
arm "${CPID[A]}" 3 "chat-sudo test A" && arm "${CPID[B]}" 1 "chat-sudo test B" \
  && arm "${CPID[C]}" 0 "chat-sudo test C" && arm "${CPID[D]}" 5 "chat-sudo test D"
armrc=$?
# Re-arm A within the same authentication: the expiry moves, the unit and its
# watcher stay the same.
expiry() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["expires"])' "$STATE/$1.json" 2>/dev/null; }
a_watch=$("${SCTL[@]}" show -p MainPID --value "chatsudo-${CPID[A]}.service")
a_exp=$(expiry "${CPID[A]}")
arm "${CPID[A]}" 4 "chat-sudo test A"; rearmrc=$?
[[ $MODE == real ]] && sudo -k
check "four arms succeeded" test "$armrc" = 0
check "re-arm of A succeeded" test "$rearmrc" = 0
check "  it moved A's expiry later (+1 min)" test "$(( $(expiry "${CPID[A]}") - ${a_exp:-0} ))" -ge 55
check "  and kept the same unit and watcher" \
  test "$("${SCTL[@]}" show -p MainPID --value "chatsudo-${CPID[A]}.service")" = "$a_watch"
check "sudo -n true is refused again right after arming (no ticket left)" refused sudo -n true

if [[ $MODE == dry ]]; then
  # The failure path of arm itself: a pid that is not a Claude chat leaves nothing.
  sleep 600 & notchat=$!
  check "arming a non-chat process is refused" refused "$HELPER" arm "$notchat" 1 x
  check "  and leaves no grant file" test ! -e "$STATE/$notchat.json"
  check "  and no unit" sh -c "! ${SCTL[*]} is-active -q chatsudo-$notchat.service"
  kill "$notchat" 2>/dev/null
fi

grant_live() {  # letter
  local pid=${CPID[$1]} cg
  [[ -f $STATE/$pid.json ]] || return 1
  "${SCTL[@]}" is-active -q "chatsudo-$pid.service" || return 1
  cg=$("${SCTL[@]}" show -p ControlGroup --value "chatsudo-$pid.service")
  # cgroupfs files always report size 0: read them.
  [[ -n $cg && -d /sys/fs/cgroup$cg/run && -n $(cat "/sys/fs/cgroup$cg/watch/cgroup.procs" 2>/dev/null) ]]
}
grant_gone() {  # letter
  local pid=${CPID[$1]}
  [[ ! -e $STATE/$pid.json ]] || return 1
  ! "${SCTL[@]}" is-active -q "chatsudo-$pid.service" || return 1
  [[ -z $("${SCTL[@]}" show -p ControlGroup --value "chatsudo-$pid.service" 2>/dev/null) ]]
}
for c in A B C D; do
  check "grant $c is complete: file, running unit, watcher in watch/, run/ cgroup" grant_live "$c"
  out=$(inside "$c" "$(run_cmd) sh -c 'id -u; cat /proc/self/cgroup'"); rc=$?
  check "run from inside chat $c works and runs as uid $ROOT_UID" \
    test "$rc" = 0 -a "$(head -1 <<<"$out")" = "$ROOT_UID"
  check "  inside the grant's run/ cgroup" grep -q "chatsudo-${CPID[$c]}.service/run$" <<<"$out"
done
if [[ $MODE == real ]]; then
  check "run from this shell (outside every armed tree) is refused" refused "$CSUDO" true
  check "run from a tty-less new session is refused" refused setsid -w "$CSUDO" true
  check "sudo -n true is still refused from outside" refused sudo -n true
else
  check "run from this shell (outside every armed tree) is refused" refused "$HELPER" run true
fi
check_count 4 "the bar's count shows the four grants"

# ============================================================================
say "3. ending a grant is all-or-nothing, by each route"
start_root_procs() {  # letter: a root background job, and a root shell reading a pipe that a
  # long-lived user process holds open, both started through run under the grant
  local c=$1 r
  r=$(run_cmd)
  inside "$c" "mkfifo $T/pipe-$c
bash -c 'exec -a cswriter-$c sleep 3600' > $T/pipe-$c &
$r bash -c 'exec -a cstest-bg-$c sleep 3600' </dev/null >$T/bg-$c.log 2>&1 &
$r bash -c 'exec -a cstest-sh-$c cat' < $T/pipe-$c >$T/sh-$c.log 2>&1 &
sleep 2" >/dev/null
}
# Processes whose argv[0] is the marker: the commands themselves, not the
# helper invocations still carrying the marker in their arguments.
procs_of() { pgrep -f "^cstest-[a-z]*-$1( |$)"; }
declare -A ROOTUP   # letter -> 1 when both root processes were seen running
check_root_procs_up() {  # letter
  local c=$1
  ROOTUP[$c]=0
  if pgrep -f "^cstest-bg-$c( |$)" -u "$ROOT_UID" >/dev/null && pgrep -f "^cstest-sh-$c( |$)" -u "$ROOT_UID" >/dev/null; then
    ROOTUP[$c]=1
  fi
  check "  chat $c: root background job running under the grant" \
    test "$(pgrep -f "^cstest-bg-$c( |$)" -u "$ROOT_UID" | wc -l)" -ge 1 \
    || sed 's/^/        /' "$T/bg-$c.log" 2>/dev/null
  check "  chat $c: root shell holding a pipe running under the grant" \
    test "$(pgrep -f "^cstest-sh-$c( |$)" -u "$ROOT_UID" | wc -l)" -ge 1 \
    || sed 's/^/        /' "$T/sh-$c.log" 2>/dev/null
}
check_gone() {  # letter route: what must hold the moment the grant has ended
  local c=$1 why=$2
  check "$why: grant $c's file, unit and cgroup are gone" grant_gone "$c"
  if [[ ${ROOTUP[$c]:-0} == 1 ]]; then
    check "$why: no process started under grant $c survives" test -z "$(procs_of "$c")"
  else
    bad "$why: survival not exercised (grant $c's root processes never started)"
  fi
}
check_refused_after() {  # letter route: from inside the chat, if it still runs
  local c=$1 why=$2
  kill -0 "${CPID[$c]}" 2>/dev/null || return 0
  check_refused_inside "$why: run from inside chat $c is refused again" "$c" "$(run_cmd) true"
  if [[ $MODE == real ]]; then
    check_refused_inside "$why: sudo -n true from inside chat $c needs the password" "$c" "sudo -n true"
  fi
}
check_ended() { check_gone "$1" "$2"; check_refused_after "$1" "$2"; }
inside_async() {  # letter command...: start a job without waiting for it
  local c=$1; shift
  local d=${CDIR[$c]} n
  n=$(jobid)
  printf '%s\n' "$*" > "$d/job.$n.tmp"; mv "$d/job.$n.tmp" "$d/job.$n.sh"
  ASYNC_JOB=$n
}
wait_job() {  # letter id: wait (up to 30 s) for an async job to finish
  local i
  for i in $(seq 600); do [[ -e ${CDIR[$1]}/job.$2.rc ]] && return 0; sleep 0.05; done
  return 1
}

# Root processes under every grant first: B expires a minute after arming.
for c in A D C B; do start_root_procs "$c"; check_root_procs_up "$c"; done

# A: explicit disarm, raced by a tight loop of runs from inside the tree. The
# loop is a foreground job of the chat's runner, so its runs stay descendants.
: > "$T/race-A"
r=$(run_cmd)
inside_async A "while [ -e $T/race-A ]; do $r bash -c 'exec -a cstest-race-A sleep 3600' </dev/null >/dev/null 2>&1 & sleep 0.02; done"
race_job=$ASYNC_JOB
sleep 1.5
check "  chat A: racing runs were starting root processes before the disarm" \
  test "$(pgrep -fc '^cstest-race-A( |$)')" -ge 1
disarm_one "${CPID[A]}" >/dev/null
check_gone A "disarm"
# The bar right after the disarm: A is gone from it, and it counts exactly the
# grants still live among B, C and D (measured on both sides of the read, so
# B expiring in between cannot make it wrong).
live_bcd() { local c n=0; for c in B C D; do grant_live "$c" && n=$((n + 1)); done; echo "$n"; }
before=$(live_bcd); seen=$(bar); after=$(live_bcd)
read -r n pids <<<"$seen"
check "disarm: the bar no longer counts A (bar shows ${n:-nothing} [${pids:-}], live among B/C/D: $before/$after)" \
  sh -c '[ "$1" = "$2" -o "$1" = "$3" ] && ! printf " %s " "$4" | grep -q " $5 "' _ "$n" "$before" "$after" " $pids " "${CPID[A]}"
sleep 2   # the loop keeps firing runs after the disarm
check "disarm: none of the runs racing it or fired after it left a process" test -z "$(pgrep -f '^cstest-race-A( |$)')"
# Stop the loop and let its job finish before anything else goes to chat A's
# runner, which runs one job at a time.
rm -f "$T/race-A"
check "  chat A's racing loop stopped" wait_job A "$race_job"
check_refused_after A "disarm"

# D: the watcher is killed (by a root process under the grant): fail closed.
wpid=$("${SCTL[@]}" show -p MainPID --value "chatsudo-${CPID[D]}.service")
inside D "$(run_cmd) kill -KILL $wpid" >/dev/null
for i in $(seq 100); do grant_gone D && break; sleep 0.1; done
check_ended D "watcher killed"

# C: the chat exits.
kill -KILL "${CPID[C]}"
for i in $(seq 100); do grant_gone C && break; sleep 0.1; done
check_ended C "chat exited"

# B: expiry (armed for 1 minute, the shortest the helper allows).
echo "  waiting for grant B to expire (up to 90 s)..."
for i in $(seq 900); do grant_gone B && break; sleep 0.1; done
check_ended B "expiry"

check_count 0 "afterwards the bar's count is 0"
check "afterwards no chatsudo unit for the test chats is active" \
  test -z "$(for c in A B C D; do "${SCTL[@]}" show -p ActiveState --value "chatsudo-${CPID[$c]}.service" | grep -v '^inactive$'; done)"
if [[ $MODE == real ]]; then
  check "afterwards sudo -n true is refused" refused sudo -n true
  check "afterwards csudo is refused from this shell" refused "$CSUDO" true
fi

# ============================================================================
say "summary: $PASS passed, $FAIL failed ($MODE mode)"
if [[ $MODE == dry ]]; then
  echo "  dry mode: sections 2-3 ran the helper source in your user systemd manager (no root)."
  echo "  The real run proves the same against the installed helper as root."
fi
(( FAIL == 0 ))
