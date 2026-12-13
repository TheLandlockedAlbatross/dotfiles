#!/usr/bin/env bash
####################################################################################################
# Tests for ~/.config/shell/hist-combine and the `h merge` / `h m` subcommand in
# ~/.zsh/custom/history.zsh and ~/.bash/custom/history.bash.
#
# Self-contained and safe: everything happens under a fresh mktemp directory with a fake HOME
# there. No real history file is read or written; every shell started here is zsh -f or
# bash --norc --noprofile, and each one first checks that HOME and HISTFILE point inside the
# test directory (exit 99 otherwise). The script refuses to start if that can not be arranged.
#
# Usage: test_hist_combine.sh [-k]     (-k keeps the test directory for a look afterwards)
# Prints PASS/FAIL per case and exits non-zero if anything failed. Takes about a minute (the
# concurrency cases run 200+ merges, one case waits out a stale zsh lock: 10 s).
####################################################################################################

set -u
keep=0
[[ "${1:-}" == "-k" ]] && keep=1

src_home="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
TOOL_SRC="${src_home}/.config/shell/hist-combine"
MERGE_SRC="${src_home}/.config/shell/hist-merge"
RCZ="${src_home}/.zsh/custom/history.zsh"
RCB="${src_home}/.bash/custom/history.bash"
for f in "${TOOL_SRC}" "${MERGE_SRC}" "${RCZ}" "${RCB}"; do
    [[ -f "${f}" ]] || { echo "missing ${f}"; exit 2; }
done

REAL_HOME="${HOME}"
W="$(mktemp -d -p "${TMPDIR:-/tmp}" hist-combine-test.XXXXXX)" || exit 2
W="$(cd "${W}" && pwd -P)"
case "${W}" in
    "${REAL_HOME}"|"${REAL_HOME}"/*) echo "refusing: test dir ${W} is inside the real HOME"; exit 2 ;;
esac
cleanup() { chmod -R u+rwx "${W}" 2>/dev/null; (( keep )) && echo "kept ${W}" || rm -rf "${W}"; }
trap cleanup EXIT

export HOME="${W}/home"
unset HISTFILE HISTORY_SCOPE HISTORY_SCOPE_ZSH HISTORY_SCOPE_BASH HISTORY_MODE HISTORY_MODE_ZSH \
      HISTORY_MODE_BASH XDG_STATE_HOME HIST_COMBINE_FAULT TLA_HISTFILE TMUX ZDOTDIR PROMPT_COMMAND
export ZDOTDIR="${HOME}"
mkdir -p "${HOME}/.config/shell"
cp "${TOOL_SRC}" "${HOME}/.config/shell/hist-combine"
cp "${MERGE_SRC}" "${HOME}/.config/shell/hist-merge"
chmod 755 "${HOME}/.config/shell/hist-combine" "${HOME}/.config/shell/hist-merge"
T="${HOME}/.config/shell/hist-combine"
if [[ "${HOME}" == "${REAL_HOME}" || "${HOME}" != "${W}"/* ]]; then
    echo "refusing: HOME is not the fake one"; exit 2
fi
cd "${W}" || exit 2
umask 077

npass=0
nfail=0
pass() { echo "PASS  $1"; npass=$((npass + 1)); }
fail() { echo "FAIL  $1${2:+: $2}"; nfail=$((nfail + 1)); }
check() {   # check NAME COMMAND...
    local name="$1"; shift
    if "$@"; then pass "${name}"; else fail "${name}"; fi
}

# mk FILE PYTHON-BYTES-LITERAL: write exact bytes, mode 0600
mk() { python3 -c 'import sys; open(sys.argv[1], "wb").write(eval(sys.argv[2]))' "$1" "$2"; chmod 600 "$1"; }
# is FILE PYTHON-BYTES-LITERAL: file holds exactly these bytes
is() { python3 -c 'import sys; sys.exit(0 if open(sys.argv[1], "rb").read() == eval(sys.argv[2]) else 1)' "$1" "$2"; }
h256() { sha256sum "$1" | cut -c1-64; }
mode() { stat -c '%a' "$1"; }
grepq() { grep -q -- "$@"; }
# tool: run hist-combine, output in $out, status in $rc
tool() { out="$("${T}" "$@" 2>&1)"; rc=$?; }
has() { [[ "${out}" == *"$1"* ]]; }
backups() { ls "${HOME}/.local/state/hist-combine" 2>/dev/null | wc -l; }
show() { (( nfail )) && printf '      | %s\n' "${out//$'\n'/$'\n      | '}"; return 0; }

guard_files() {   # no test may ever name a real history file
    local f
    for f in "$@"; do
        case "$(realpath -m -- "${f}")" in
            "${W}"/*) ;;
            *) echo "ABORT: ${f} is outside the test dir"; exit 3 ;;
        esac
    done
}

echo "test dir: ${W}"

####################################################################################################
echo "== zsh format"
mkdir -p z && cd z
mk p.zsh_history 'b": 100:0;a\n: 300:0;c\n"'
mk s1 'b": 200:0;b\n: 100:0;a\n: 400:0;multi\\\nline\n"'
tool -p p.zsh_history s1
check "zsh: sorted merge, duplicate dropped, multi-line kept whole" \
    is p.zsh_history 'b": 100:0;a\n: 200:0;b\n: 300:0;c\n: 400:0;multi\\\nline\n"'
check "zsh: counts reported (3 read, 2 new, 1 duplicate)" has "s1: 3 read, 2 new, 1 duplicate"

mk p2.zsh_history 'b": 100:0;a\n: 300:0;c\n"'
mk s2 'b": 150:0;echo ends\\ \n: 160:0;echo \x83\xbc\x83\xa3\xff\xfe \xc3\xa9 \xe6\x83\xb7\xa5\n: 170:0;crlf\r\n: 175:0;nul\x00byte\n: 180:0;  spaced  \n: 180:0; lead\n: 190:0;ls  -l\n: 190:0;ls -l\n"'
tool -p p2.zsh_history s2
check "zsh: backslash-ending (written as '\\ '), metafied/non-UTF-8, CRLF, NUL, blanks byte-exact" \
    is p2.zsh_history 'b": 100:0;a\n: 150:0;echo ends\\ \n: 160:0;echo \x83\xbc\x83\xa3\xff\xfe \xc3\xa9 \xe6\x83\xb7\xa5\n: 170:0;crlf\r\n: 175:0;nul\x00byte\n: 180:0;  spaced  \n: 180:0; lead\n: 190:0;ls  -l\n: 190:0;ls -l\n: 300:0;c\n"'
mk s2b 'b": 170:0;crlf\n"'
tool -p p2.zsh_history s2b
check "zsh: 'crlf\\r' and 'crlf' are different commands (zsh keeps the \\r)" has "1 new"

mk p3.zsh_history 'b": 100:0;a\n"'
mk s3 'b": 200:0;no-newline"'
tool -p p3.zsh_history s3
check "zsh: source whose last line has no newline: entry kept, newline added" \
    is p3.zsh_history 'b": 100:0;a\n: 200:0;no-newline\n"'

mk p4.zsh_history 'b": 100:0;a\n: 150:0;partial"'
mk s4 'b": 120:0;s\n: 200:0;later\n"'
tool -p p4.zsh_history s4
check "zsh: primary's unfinished last line (no newline) stays last, untouched" \
    is p4.zsh_history 'b": 100:0;a\n: 120:0;s\n: 200:0;later\n: 150:0;partial"'

mk p5.zsh_history 'b": 100:0;a\n: 700:0;pcut\\\n"'
mk s5 'b": 800:0;later\n: 600:0;scut\\\n"'
tool -p p5.zsh_history s5
check "zsh: entry cut mid-write (dangling continuation): skipped in source, kept last in primary" \
    is p5.zsh_history 'b": 100:0;a\n: 800:0;later\n: 700:0;pcut\\\n"'
check "zsh: the skipped cut entry is reported" has "skipped its unfinished last entry"

mk p6.zsh_history 'b": 100:0;a\n"'
mk s6 'b": 0:0;zero\n: 9999999999:0;future\n: 500:0;x\n: 50:0;y\n"'
tool -p p6.zsh_history s6
check "zsh: timestamp 0 first, future last, out-of-order source sorted" \
    is p6.zsh_history 'b": 0:0;zero\n: 50:0;y\n: 100:0;a\n: 500:0;x\n: 9999999999:0;future\n"'

: > p7.zsh_history; chmod 600 p7.zsh_history
mk s7 'b": 5:0;one\n"'
: > empty
tool -p p7.zsh_history empty
check "zsh: empty source: nothing new, nothing written" bash -c "[[ \$(stat -c %s p7.zsh_history) == 0 ]]"
tool -p p7.zsh_history s7
check "zsh: empty primary (format from its name) takes the source" is p7.zsh_history 'b": 5:0;one\n"'

python3 -c 'open("long","wb").write(b": 300:0;echo " + b"x" * 2000000 + b"\n")'; chmod 600 long
mk p8.zsh_history 'b": 100:0;a\n"'
tool -p p8.zsh_history long
check "zsh: 2 MB line round trips" python3 -c 'import sys; d=open("p8.zsh_history","rb").read(); sys.exit(0 if d == b": 100:0;a\n" + open("long","rb").read() else 1)'

mk p9.zsh_history 'b"plain-a\nplain-b\n"'
mk s9 'b"plain-b\nplain-c\nplain-c\n"'
tool -p p9.zsh_history s9
check "zsh plain (no extended_history): duplicate of primary dropped, repeats in one file kept" \
    is p9.zsh_history 'b"plain-a\nplain-b\nplain-c\nplain-c\n"'
mk p10.zsh_history 'b": 100:0;t1\n"'
mk s10 'b": 300:0;t3\nplain-x\n: 200:0;t2\n\\: colon\n"'
tool -p p10.zsh_history s10
check "zsh mixed timestamped/plain: plain entries go first, in file order" \
    is p10.zsh_history 'b"plain-x\n\\: colon\n: 100:0;t1\n: 200:0;t2\n: 300:0;t3\n"'

mk p11.zsh_history 'b": 100:0;ls\n: 200:0;pwd\n"'
mk s11 'b": 300:0;ls\n"'
cp p11.zsh_history p11b.zsh_history
tool -p p11.zsh_history s11
check "zsh: same command at another time is kept by default" is p11.zsh_history 'b": 100:0;ls\n: 200:0;pwd\n: 300:0;ls\n"'
tool -a -p p11b.zsh_history s11
check "zsh -a: same command at another time collapses to the latest" is p11b.zsh_history 'b": 200:0;pwd\n: 300:0;ls\n"'

mk p12.zsh_history 'b": 100:0;a\n"'
mk s12 'b": 100:5;a\n"'
tool -p p12.zsh_history s12
check "zsh: same time + same command with another elapsed is a duplicate" has "0 new, 1 duplicate"
cd "${W}"

####################################################################################################
echo "== bash format"
mkdir -p b && cd b
mk p1.bash_history 'b"#100\nfoo\n#300\nbar\n"'
mk s1 'b"#200\nfor i in 1\ndo echo\ndone\n#100\nfoo\n"'
tool -p p1.bash_history s1
check "bash: multi-line timestamped entry kept whole, sorted, duplicate dropped" \
    is p1.bash_history 'b"#100\nfoo\n#200\nfor i in 1\ndo echo\ndone\n#300\nbar\n"'
check "bash: counts (2 read, 1 new, 1 duplicate)" has "s1: 2 read, 1 new, 1 duplicate"

mk p2.bash_history 'b"#100\nfoo\n"'
mk s2 'b"#200\n#1234567\nls\n#400\n#99\n"'
tool -p p2.bash_history s2
check "bash: a '#123...' command line is a timestamp, as bash reads it (last of a run wins)" \
    is p2.bash_history 'b"#100\nfoo\n#200\n#1234567\nls\n"'
check "bash: timestamp lines with no command at the end are skipped" has "skipped its unfinished last entry"

mk p3.bash_history 'b"#5\nls\n"'
mk s3 'b"#5\r\nls\r\n"'
tool -p p3.bash_history s3
check "bash: CRLF copy of an entry is a duplicate (bash strips the \\r)" has "0 new, 1 duplicate"
mk s3b 'b"#6\r\nnew\x00nul \xff\xfe \xc3\xa9\r\n"'
tool -p p3.bash_history s3b
check "bash: CRLF + NUL + non-UTF-8 entry copied byte for byte" is p3.bash_history 'b"#5\nls\n#6\r\nnew\x00nul \xff\xfe \xc3\xa9\r\n"'

mk p4.bash_history 'b"#100\na\n"'
mk s4 'b"#100\n#200\n"'
tool -p p4.bash_history s4
check "bash: a file of only timestamps: 0 read, nothing written" bash -c "grep -q 's4: 0 read, 0 new' <<< \"\$0\" && grep -q 'nothing new' <<< \"\$0\"" "${out}"

mk p5.bash_history 'b"ls\npwd\n"'
mk s5 'b"#100\na\n"'
tool -p p5.bash_history s5
check "bash: plain primary (no HISTTIMEFORMAT) + timestamped source: plain first" is p5.bash_history 'b"ls\npwd\n#100\na\n"'
mk p6.bash_history 'b"ls\n"'
mk s6 'b"#100\nmulti\nline\n"'
h6="$(h256 p6.bash_history)"
tool -p p6.bash_history s6
check "bash: refuses a result bash would read with multi-line entries split" bash -c "[[ ${rc} == 1 && \$(sha256sum p6.bash_history | cut -c1-64) == ${h6} ]]"
has "multi-line entries as separate lines" || fail "bash: split refusal message"
mk p7.bash_history 'b"#100\na\n"'
mk s7.bash_history 'b"x\ny\nx\n"'
tool -p p7.bash_history s7.bash_history
check "bash: plain source into timestamped primary: plain entries first, repeats in a file kept" \
    is p7.bash_history 'b"x\ny\nx\n#100\na\n"'
mk p8.bash_history 'b"#100\na\n#150\npartial"'
mk s8 'b"#120\nb\n#200\nc"'
tool -p p8.bash_history s8
check "bash: no-newline last line: kept last in primary, newline added in source" \
    is p8.bash_history 'b"#100\na\n#120\nb\n#200\nc\n#150\npartial"'
mk p9.bash_history 'b"#100\n leading space cmd\n#200\ntrailing  \n"'
mk s9 'b"#100\nleading space cmd\n"'
tool -p p9.bash_history s9
check "bash: leading/trailing blanks are part of the command (not trimmed)" \
    is p9.bash_history 'b"#100\n leading space cmd\n#100\nleading space cmd\n#200\ntrailing  \n"'
cd "${W}"

####################################################################################################
echo "== format detection and refusals"
mkdir -p r && cd r
mk z.zsh_history 'b": 100:0;a\n"'
mk bsrc 'b"#100\nb\n"'
mk zsrc 'b": 100:0;z\n"'
mk b.bash_history 'b"#100\na\n"'
mk fish 'b"- cmd: ls\n  when: 100\n"'
hz="$(h256 z.zsh_history)"; hb="$(h256 b.bash_history)"
tool -p z.zsh_history bsrc
check "refuse bash source into zsh primary, naming file and both formats" \
    bash -c "[[ ${rc} == 1 ]] && grep -q 'bsrc is a bash history' <<< \"\$0\" && grep -q 'is a zsh history' <<< \"\$0\"" "${out}"
tool -p b.bash_history zsrc
check "refuse zsh source into bash primary" bash -c "[[ ${rc} == 1 ]] && grep -q 'zsrc is a zsh history' <<< \"\$0\"" "${out}"
tool -p z.zsh_history fish
check "refuse a fish file" bash -c "[[ ${rc} == 1 ]] && grep -q 'fish history' <<< \"\$0\"" "${out}"
mk plain.bash_history 'b"ls\n"'
tool -p z.zsh_history plain.bash_history
check "plain source named *bash_history* refused into a zsh primary (name is the tie-breaker)" bash -c "[[ ${rc} == 1 ]] && grep -q 'by its name' <<< \"\$0\"" "${out}"
mk plainprim 'b"ls\n"'
mk plainsrc 'b"pwd\n"'
tool -p plainprim plainsrc
check "primary with no timestamps and no telling name is refused without --shell" bash -c "[[ ${rc} == 1 ]]"
tool -s zsh -p plainprim plainsrc
check "... and accepted with --shell zsh" is plainprim 'b"ls\npwd\n"'
mk zcontent.bash_history 'b": 100:0;zz\n"'
tool -p z.zsh_history zcontent.bash_history
check "content beats name (zsh content in a file named bash_history merges into zsh)" bash -c "[[ ${rc} == 0 ]]"
mk z.zsh_history 'b": 100:0;a\n"'; hz="$(h256 z.zsh_history)"
ln -s z.zsh_history zlink
ln z.zsh_history zhard
tool -p z.zsh_history zlink
check "refuse primary given again through a symlink" bash -c "[[ ${rc} == 1 ]] && grep -q 'is the primary itself' <<< \"\$0\"" "${out}"
tool -p zlink zhard
check "refuse primary given again through a hard link (primary named via symlink)" bash -c "[[ ${rc} == 1 ]] && grep -q 'is the primary itself' <<< \"\$0\"" "${out}"
tool -p z.zsh_history zsrc
check "refuse a primary with other hard links" bash -c "[[ ${rc} == 1 ]] && grep -q 'hard link' <<< \"\$0\"" "${out}"
rm zhard
tool -p z.zsh_history nosuch
check "refuse a missing source" bash -c "[[ ${rc} == 1 ]] && grep -q 'no such file' <<< \"\$0\"" "${out}"
mkdir adir
tool -p z.zsh_history adir
check "refuse a directory" bash -c "[[ ${rc} == 1 ]] && grep -q 'is a directory' <<< \"\$0\"" "${out}"
mk unread 'b": 1:0;x\n"'; chmod 000 unread
tool -p z.zsh_history unread
check "refuse an unreadable source" bash -c "[[ ${rc} == 1 ]] && grep -q 'cannot read' <<< \"\$0\"" "${out}"
chmod 600 unread
tool -p z.zsh_history
check "refuse an empty file list (usage, status 2)" bash -c "[[ ${rc} == 2 ]]"
tool -p z.zsh_history ""
check "refuse an empty file name" bash -c "[[ ${rc} == 1 ]]"
tool -p missing.zsh_history zsrc
check "refuse a missing primary (it is not created)" bash -c "[[ ${rc} == 1 && ! -e missing.zsh_history ]]"
tool zsrc
check "refuse when there is no primary at all" bash -c "[[ ${rc} == 2 ]]"
tool -p adir zsrc
check "refuse a directory as primary" bash -c "[[ ${rc} == 1 ]]"
tool -q -p z.zsh_history zsrc
check "unknown option is a usage error" bash -c "[[ ${rc} == 2 ]]"
check "no refusal touched the primaries" bash -c "[[ \$(sha256sum z.zsh_history | cut -c1-64) == ${hz} && \$(sha256sum b.bash_history | cut -c1-64) == ${hb} ]]"
mk real.zsh_history 'b": 100:0;a\n"'
ln -s real.zsh_history viasym
tool -p viasym zsrc
check "symlinked primary: written through, link kept" bash -c "[[ -L viasym ]] && [[ \$(cat real.zsh_history) == *z* ]] && [[ ! -e viasym.LOCK && ! -e real.zsh_history.LOCK ]]"
cd "${W}"

####################################################################################################
echo "== dry run, backup, mode, idempotence, symmetry"
mkdir -p d && cd d
mk p.zsh_history 'b": 100:0;a\n: 300:0;c\n"'
mk s 'b": 200:0;b\n"'
h0="$(h256 p.zsh_history)"; m0="$(stat -c '%i %Y %s' p.zsh_history)"; nb0="$(backups)"
tool -n -p p.zsh_history s
check "dry run: prints counts" has "s: 1 read, 1 new, 0 duplicate"
check "dry run: primary byte-identical, same inode/mtime, no backup, no lock, no temp" \
    bash -c "[[ \$(sha256sum p.zsh_history | cut -c1-64) == ${h0} && \"\$(stat -c '%i %Y %s' p.zsh_history)\" == '${m0}' && \$(ls ${HOME}/.local/state/hist-combine 2>/dev/null | wc -l) == ${nb0} && -z \"\$(ls -A | grep -v -x -e p.zsh_history -e s)\" ]]"
tool -p p.zsh_history s
bk="$(sed -n 's/.*backup of the old file: //p' <<< "${out}")"; bk="${bk/#\~/${HOME}}"
check "backup path printed and file exists" test -f "${bk}"
check "backup is byte-identical to the old primary" bash -c "[[ \$(sha256sum '${bk}' | cut -c1-64) == ${h0} ]]"
check "backup mode 0600" bash -c "[[ \$(stat -c %a '${bk}') == 600 ]]"
check "backup directory mode 0700" bash -c "[[ \$(stat -c %a '${HOME}/.local/state/hist-combine') == 700 ]]"
h1="$(h256 p.zsh_history)"; nb1="$(backups)"
tool -p p.zsh_history s
check "idempotent: second merge writes nothing (no change, no new backup)" \
    bash -c "[[ \$(sha256sum p.zsh_history | cut -c1-64) == ${h1} && \$(ls ${HOME}/.local/state/hist-combine | wc -l) == ${nb1} ]] && grep -q 'nothing new' <<< \"\$0\"" "${out}"

mk A 'b": 100:0;a1\n: 200:0;shared\n: 250:0;plain-dup-later\nplainA\n: 300:0;a3\n"'
mk B 'b": 150:0;b1\n: 200:0;shared\nplainA\nplainB\n: 400:0;b4\n"'
cp A A2; cp B B2; chmod 600 A2 B2
tool -s zsh -p B A
tool -s zsh -p A2 B2
check "symmetry: A into B and B into A give the same set of entries" python3 - <<'EOF'
import importlib.machinery, os, sys
t = importlib.machinery.SourceFileLoader("hc", os.environ["HOME"] + "/.config/shell/hist-combine").load_module()
def s(f):
    return set((e[0], e[1]) for e in t.parse_zsh(open(f, "rb").read()).entries)
sys.exit(0 if s("B") == s("A2") else 1)
EOF
check "symmetry: the order rule gives the same timestamped order" bash -c "diff <(grep '^:' B) <(grep '^:' A2) >/dev/null"

(umask 000; mk loose.zsh_history 'b": 1:0;x\n"'; chmod 644 loose.zsh_history; "${T}" -p loose.zsh_history s >/dev/null 2>&1)
check "result mode 0600 even with umask 000 and a 0644 primary" bash -c "[[ \$(stat -c %a loose.zsh_history) == 600 ]]"
(umask 000; mk tight.zsh_history 'b": 1:0;x\n"'; "${T}" -p tight.zsh_history s >/dev/null 2>&1)
check "result mode 0600 with umask 000 and a 0600 primary" bash -c "[[ \$(stat -c %a tight.zsh_history) == 600 ]]"
cd "${W}"

####################################################################################################
echo "== failures leave the primary identical"
mkdir -p f && cd f
mk s 'b": 200:0;new\n"'
mkdir ro; mk ro/p.zsh_history 'b": 100:0;a\n"'; hr="$(h256 ro/p.zsh_history)"; chmod 500 ro
tool -p ro/p.zsh_history s
check "unwritable directory: refused, primary identical" bash -c "[[ ${rc} == 1 && \$(sha256sum ro/p.zsh_history | cut -c1-64) == ${hr} ]]"
chmod 700 ro
mk p.zsh_history 'b": 100:0;a\n"'; hp="$(h256 p.zsh_history)"
mkdir -p nostate; chmod 500 nostate
out="$(XDG_STATE_HOME="${W}/f/nostate" "${T}" -p p.zsh_history s 2>&1)"; rc=$?
check "backup can not be written: clean refusal (no traceback), primary identical, no temp left" \
    bash -c "[[ ${rc} == 1 && \$(sha256sum p.zsh_history | cut -c1-64) == ${hp} ]] && ! ls -A | grep -q 'hist-combine-.*\.tmp' && grep -q 'was not changed' <<< \"\$0\" && ! grep -q Traceback <<< \"\$0\"" "${out}"
chmod 700 nostate
for point in after-temp after-backup before-rename; do
    mk p.zsh_history 'b": 100:0;a\n"'; hp="$(h256 p.zsh_history)"; ip="$(stat -c %i p.zsh_history)"
    HIST_COMBINE_FAULT="${point}" "${T}" -p p.zsh_history s >/dev/null 2>&1; rc=$?
    check "killed (SIGKILL) ${point}: primary byte-identical, same inode" \
        bash -c "[[ ${rc} == 137 && \$(sha256sum p.zsh_history | cut -c1-64) == ${hp} && \$(stat -c %i p.zsh_history) == ${ip} ]]"
    rm -f p.zsh_history.LOCK
done
check "killed runs leave their temp file behind (documented)" bash -c "ls -A | grep -q 'hist-combine-.*\.tmp'"
tool -p p.zsh_history s
check "next run removes temp files of dead runs and merges" bash -c "[[ ${rc} == 0 ]] && ! ls -A | grep -q 'hist-combine-.*\.tmp'"
mk p.zsh_history 'b": 100:0;a\n"'
HIST_COMBINE_FAULT=after-rename "${T}" -p p.zsh_history s >/dev/null 2>&1
check "killed right after the rename: primary is the complete new file" is p.zsh_history 'b": 100:0;a\n: 200:0;new\n"'
check "... and its zsh lock is left behind (stale)" test -L p.zsh_history.LOCK
mk s2 'b": 300:0;third\n"'
t0=$(date +%s)
tool -p p.zsh_history s2
t1=$(date +%s)
check "a stale PRIMARY.LOCK is taken over after zsh's 10 s rule" bash -c "[[ ${rc} == 0 && $((t1 - t0)) -ge 8 && ! -e p.zsh_history.LOCK ]]"
cd "${W}"

####################################################################################################
echo "== locking and concurrent appends"
mkdir -p c && cd c
mk p.zsh_history 'b": 1:0;start\n"'
mk p.held 'b": 2:0;held\n"'
ln -s "/pid-1/host-x" p.zsh_history.LOCK
tool -p p.zsh_history p.held &
tp=$!
sleep 2
check "a fresh PRIMARY.LOCK (held by a zsh) makes the merge wait" is p.zsh_history 'b": 1:0;start\n"'
rm -f p.zsh_history.LOCK
wait "${tp}"
check "... and it merges once the lock is gone" grepq held p.zsh_history
python3 - p.zsh_history <<'EOF' &
import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR); fcntl.lockf(fd, fcntl.LOCK_EX); time.sleep(2)
EOF
lp=$!
sleep 0.3
mk p.fc 'b": 3:0;fcntl\n"'
s0=$(date +%s%N); "${T}" -p p.zsh_history p.fc >/dev/null 2>&1; s1=$(date +%s%N)
wait "${lp}"
check "an fcntl lock on the primary (hist_fcntl_lock) makes the merge wait" bash -c "[[ $(( (s1 - s0) / 1000000 )) -ge 1200 ]] && grep -q fcntl p.zsh_history"

# Unlocked appender (like bash's history -a): merges each adding one entry while a background
# loop appends lines with >> (no lock). No appended line may be lost or doubled. Run twice:
# 200 merges with an appender about every 2 ms (far faster than anyone types), and 20 merges
# with an appender as fast as the shell can go.
appender_case() {   # appender_case MERGES SLEEP LABEL
    local merges="$1" nap="$2" label="$3" i n mfail=0
    rm -f stop appended.count m[0-9]*
    mk p.zsh_history 'b": 1:0;start\n"'
    for i in $(seq 1 "${merges}"); do printf ': %d:0;merged-%d\n' "$((1000 + i))" "${i}" > "m${i}"; done
    ( n=0; while [[ ! -e stop ]] && (( n < 300000 )); do n=$((n + 1)); printf ': %d:0;appended-%d\n' "$((5000000 + n))" "${n}" >> p.zsh_history; [[ "${nap}" == 0 ]] || sleep "${nap}"; done; echo "${n}" > appended.count ) &
    local ap=$!
    sleep 0.2
    for i in $(seq 1 "${merges}"); do "${T}" -p p.zsh_history "m${i}" > merge.out 2>&1 || { mfail=$((mfail + 1)); cat merge.out >> merge.fail; }
        rm -f "${HOME}/.local/state/hist-combine/"*p.zsh_history.*   # keep the disk use small
    done
    touch stop; wait "${ap}"
    local na; na="$(cat appended.count)"
    check "${label}: all ${merges} merges succeeded" bash -c "[[ ${mfail} == 0 ]]"
    check "${label}: none of ${na} appended lines lost or doubled, every merged entry there once" python3 - "${na}" "${merges}" <<'EOF'
import collections, re, sys
n, merges = int(sys.argv[1]), int(sys.argv[2])
d = open("p.zsh_history", "rb").read().decode()
c = collections.Counter(re.findall(r"appended-(\d+)\n", d))
m = collections.Counter(re.findall(r"merged-(\d+)\n", d))
ok = all(c[str(i)] == 1 for i in range(1, n + 1)) and len(c) == n
ok = ok and all(m[str(i)] == 1 for i in range(1, merges + 1)) and len(m) == merges
sys.exit(0 if ok else 1)
EOF
    check "${label}: every line whole" python3 -c '
import re,sys
ls=open("p.zsh_history","rb").read().split(b"\n")
sys.exit(0 if ls[-1]==b"" and all(re.match(rb"^: \d+:0;(start|merged-\d+|appended-\d+)$", l) for l in ls[:-1]) else 1)'
}
appender_case 200 0.002 "unlocked appender every ~2 ms"
appender_case 20 0 "unlocked appender flat out"

# A real zsh appending under its own lock (inc_append_history writes each command as it is
# entered) while merges run. zsh's per-command append does not wait for a held lock: the entry
# stays pending and goes out with the next command's append, or at exit (rcs is set so the
# exit save happens, as in a normal interactive shell).
mk p.zsh_history 'b": 1:0;start\n"'
for i in $(seq 1 60); do printf ': %d:0;zmerged-%d\n' "$((1000 + i))" "${i}" > "zm${i}"; done
{
    echo "[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99"
    echo "PS1=; setopt rcs extended_history inc_append_history no_prompt_cr no_prompt_sp; HISTSIZE=100000 SAVEHIST=100000"
    for i in $(seq 1 300); do echo ": zappend-${i}; sleep 0.005"; done
} > zapp.zsh
HISTFILE="${W}/c/p.zsh_history" zsh -f -i < zapp.zsh > zapp.out 2>&1 &
zp=$!
mfail=0
for i in $(seq 1 60); do "${T}" -p p.zsh_history "zm${i}" > merge.out 2>&1 || { mfail=$((mfail + 1)); cat merge.out >> zmerge.fail; }; done
wait "${zp}"
check "zsh appending with inc_append_history during 60 merges: no entry lost or doubled" python3 - "${mfail}" <<'EOF'
import collections, re, sys
d = open("p.zsh_history", "rb").read().decode()
c = collections.Counter(re.findall(r";: zappend-(\d+); sleep", d))
m = collections.Counter(re.findall(r"zmerged-(\d+)\n", d))
ok = sys.argv[1] == "0" and all(c[str(i)] == 1 for i in range(1, 301)) and all(m[str(i)] == 1 for i in range(1, 61))
if not ok:
    print("      merges failed:", sys.argv[1], "| zsh entries missing:", [i for i in range(1, 301) if c[str(i)] == 0],
          "doubled:", [k for k, v in c.items() if v > 1], "| merged missing:", [i for i in range(1, 61) if m[str(i)] == 0])
    import os
    for f in ("zmerge.fail", "zapp.out"):
        if os.path.exists(f):
            t = open(f, "rb").read().decode(errors="replace").replace("\r", "")
            print("      " + f + ":", " ".join(l for l in t.splitlines() if "zappend" not in l and l.strip() and "%" not in l)[:600])
sys.exit(0 if ok else 1)
EOF
cd "${W}"

####################################################################################################
echo "== real zsh round trip (zsh -f writes, hist-combine merges, a fresh zsh -f reads)"
mkdir -p rz && cd rz
zwrite() {   # zwrite FILE: zsh -f -i records entries with print -s and writes them with fc -W
    guard_files "$1"
    {
        echo "[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99"
        echo " fc -p; PS1=; setopt extended_history no_prompt_cr no_prompt_sp; HISTSIZE=1000 SAVEHIST=1000"
        cat
        echo " fc -W '$1'"
    } > write.zsh
    HISTFILE="$1" zsh -f -i < write.zsh > /dev/null 2>&1
}
zlist() {   # zlist FILE: what a fresh zsh reads from FILE
    guard_files "$1"
    printf '%s\n' "[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99" \
        " fc -p; PS1=; HISTSIZE=100000; fc -R '$1'; fc -ln 1 > '$1.list'" > read.zsh
    HISTFILE="${W}/rz/unused" zsh -f -i < read.zsh > /dev/null 2>&1
    cat "$1.list"
}
zwrite "${W}/rz/A.zsh_history" <<'EOF'
 print -rs -- 'echo alpha'
 print -rs -- $'for x in 1 2\ndo echo $x\ndone'
 print -rs -- 'echo ends-in-backslash\'
 print -rs -- $'inner\\\nbackslash line'
 print -rs -- $'café 日本 raw:\x9c\x83\xff'
 print -rs -- '  spaced  '
 print -rs -- ': colon start'
EOF
sleep 1.1
zwrite "${W}/rz/B" <<'EOF'
 print -rs -- 'echo beta'
 print -rs -- $'multi\nline\\\nwith trailing backslash\\'
 print -rs -- $'üñî \x80\x9f'
EOF
check "zsh wrote metafied bytes (Meta 0x83 present)" python3 -c 'import sys; sys.exit(0 if b"\x83" in open("A.zsh_history","rb").read() else 1)'
cp A.zsh_history A.orig; cat A.zsh_history B > expect.bytes
tool -p A.zsh_history B
check "zsh round trip: merged file is A then B byte for byte" cmp -s A.zsh_history expect.bytes
zlist A.orig > la; zlist B > lb; zlist A.zsh_history > lm
check "zsh round trip: fc -R of the result lists A's entries then B's (fc -ln)" bash -c "cat la lb | cmp -s - lm && [[ \$(wc -l < lm) -ge 10 ]]"
cd "${W}"

####################################################################################################
echo "== real bash round trip (bash writes, hist-combine merges, a fresh bash reads)"
mkdir -p rb && cd rb
bwrite() {   # bwrite FILE CMDS: bash records entries with history -s and writes them with history -w
    guard_files "$1"
    HISTFILE="$1" bash --norc --noprofile -c "[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99; HISTTIMEFORMAT='%F %T '; history -c; $2; history -w"
}
blist() {
    guard_files "$1"
    HISTFILE="${W}/rb/unused" bash --norc --noprofile -c "[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99; HISTTIMEFORMAT='%s '; history -c; history -r '$1'; history" | sed 's/^ *[0-9]*  //'
}
bwrite "${W}/rb/A.bash_history" "history -s 'echo alpha'; history -s \$'for x in 1 2\\ndo echo \$x\\ndone'; history -s 'echo ends\\'; history -s \$'caf\\xc3\\xa9 \\x9c\\xff'; history -s ' lead space'"
sleep 1.1
bwrite "${W}/rb/B" "history -s 'echo beta'; history -s \$'cat <<X\\nline\\n\\nX'; history -s 'tab	in'"
cp A.bash_history A.orig; cat A.bash_history B > expect.bytes
tool -p A.bash_history B
check "bash round trip: merged file is A then B byte for byte" cmp -s A.bash_history expect.bytes
blist A.orig > la; blist B > lb; blist A.bash_history > lm
check "bash round trip: history -r of the result lists A's entries then B's" bash -c "cat la lb | cmp -s - lm && [[ \$(wc -l < lm) -ge 8 ]]"
cd "${W}"

####################################################################################################
echo "== h merge / h m inside zsh (history.zsh sourced into zsh -f -i, fake HOME)"
mkdir -p sz && cd sz
mk "${HOME}/.zsh_history" 'b": 100:0;old-one\n: 200:0;old-two\n"'
mk zsrc 'b": 150:0;src-mid\n: 250:0;src-late\n: 100:0;old-one\n"'
mk zother.zsh_history 'b": 1:0;other\n"'
mk bsrc 'b"#5\nbash-cmd\n"'
cat > sess.zsh <<EOF
[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99
unset HISTORY_SCOPE HISTORY_SCOPE_ZSH; source '${RCZ}'
[[ \$HISTFILE == ${W}/home/.zsh_history ]] || exit 98
PS1=; setopt rcs no_prompt_cr no_prompt_sp
h m ${W}/sz/zsrc > ${W}/sz/out1 2>&1
fc -ln 1 > ${W}/sz/mem1
h merge ${W}/sz/zsrc > ${W}/sz/out2 2>&1
h merge -p ${W}/sz/zother.zsh_history ${W}/sz/zsrc > ${W}/sz/out3 2>&1
h m ${W}/sz/bsrc > ${W}/sz/out4 2>&1; echo "rc=\$?" >> ${W}/sz/out4
h > ${W}/sz/hlist 2>&1
h help > ${W}/sz/help 2>&1
h merge --help > ${W}/sz/mhelp 2>&1
echo typed-after > /dev/null
EOF
HISTFILE="${HOME}/.zsh_history" zsh -f -i < sess.zsh > sess.out 2>&1; zrc=$?
check "zsh session ran (guards passed)" bash -c "[[ ${zrc} == 0 ]]"
check "zsh: h m merged into this shell's HISTFILE and reloaded the list" bash -c "grep -q '2 new, 1 duplicate' out1 && grep -q 'reloaded' out1"
check "zsh: in-memory list after h m has the merged entries in timestamp order" \
    bash -c "[[ \"\$(grep -x -e old-one -e src-mid -e old-two -e src-late mem1 | tr '\n' ' ')\" == 'old-one src-mid old-two src-late ' ]]"
check "zsh: h merge again: nothing new" grepq "nothing new" out2
check "zsh: h merge -p other: other file merged, no reload of this shell" bash -c "grep -q 'wrote' out3 && ! grep -q reloaded out3 && grep -q src-mid zother.zsh_history"
check "zsh: h m of a bash file is refused" bash -c "grep -q 'is a bash history' out4 && grep -q 'rc=1' out4"
check "zsh: h listing (hist-merge view) shows merged entries" bash -c "grep -q src-late hlist"
check "zsh: h help lists merge" bash -c "grep -q 'h m|merge' help"
check "zsh: h merge --help prints the tool help" grepq "What counts as a duplicate" mhelp
check "zsh: on disk after exit every entry is there exactly once" python3 - "${HOME}/.zsh_history" <<'EOF'
import sys, collections
d = open(sys.argv[1], "rb").read().decode()
cmds = [l.split(";", 1)[1] if l.startswith(": ") else l for l in d.splitlines()]
c = collections.Counter(cmds)
want = ["old-one", "src-mid", "old-two", "src-late", "echo typed-after > /dev/null"]
ok = all(c[w] == 1 for w in want) and any(x.startswith("h m ") for x in c) and max(c.values()) == 1
sys.exit(0 if ok else 1)
EOF
cd "${W}"

####################################################################################################
echo "== h merge / h m inside bash (history.bash sourced into bash --norc -i, fake HOME)"
mkdir -p sb && cd sb
mk "${HOME}/.bash_history" 'b"#100\nold-one\n#200\nold-two\n"'
mk bsrc 'b"#150\nsrc-mid\n#250\nsrc-late\n#100\nold-one\n"'
mk zprim.zsh_history 'b": 1:0;zp\n"'
mk zsrc 'b": 2:0;zs\n"'
cat > sess.bash <<EOF
[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99
unset HISTORY_SCOPE HISTORY_SCOPE_BASH; source '${RCB}'
[[ \$HISTFILE == ${W}/home/.bash_history ]] || exit 98
h m ${W}/sb/bsrc > ${W}/sb/out1 2>&1
history > ${W}/sb/mem1
h merge ${W}/sb/bsrc > ${W}/sb/out2 2>&1
bi=\$(stat -c %i \$HISTFILE); h merge -p ${W}/sb/zprim.zsh_history ${W}/sb/zsrc > ${W}/sb/out3 2>&1; [[ \$(stat -c %i \$HISTFILE) == \$bi ]] && echo same-inode >> ${W}/sb/out3
h m ${W}/sb/zsrc > ${W}/sb/out4 2>&1; echo "rc=\$?" >> ${W}/sb/out4
h help > ${W}/sb/help 2>&1
echo typed-after > /dev/null
EOF
HISTFILE="${HOME}/.bash_history" bash --norc --noprofile -i < sess.bash > sess.out 2>&1; brc=$?
check "bash session ran (guards passed)" bash -c "[[ ${brc} == 0 ]]"
check "bash: h m merged into this shell's HISTFILE and reloaded the list" bash -c "grep -q '2 new, 1 duplicate' out1 && grep -q 'reloaded' out1"
check "bash: in-memory list after h m has the merged entries in timestamp order" \
    bash -c "[[ \"\$(sed 's/^ *[0-9]*  [0-9-]* [0-9:]* //' mem1 | grep -x -e old-one -e src-mid -e old-two -e src-late | tr '\n' ' ')\" == 'old-one src-mid old-two src-late ' ]]"
check "bash: h merge again: nothing new" grepq "nothing new" out2
check "bash: zsh files merged into a zsh primary with -p from bash; bash file not rewritten" bash -c "grep -q 'wrote' out3 && grep -q same-inode out3 && grep -q zs zprim.zsh_history"
check "bash: h m of a zsh file into this bash history is refused" bash -c "grep -q 'is a zsh history' out4 && grep -q 'rc=1' out4"
check "bash: h help lists merge" bash -c "grep -q 'h m|merge' help"
check "bash: on disk after exit every entry is there exactly once" python3 - "${HOME}/.bash_history" <<'EOF'
import sys, collections
lines = [l for l in open(sys.argv[1], "rb").read().decode().splitlines() if not (l.startswith("#") and l[1:2].isdigit())]
c = collections.Counter(lines)
want = ["old-one", "src-mid", "old-two", "src-late", "echo typed-after > /dev/null"]
sys.exit(0 if all(c[w] == 1 for w in want) and max(c.values()) == 1 else 1)
EOF
cd "${W}"

####################################################################################################
echo "== size"
mkdir -p big && cd big
python3 - <<'EOF'
import random
random.seed(1)
with open("p.zsh_history", "wb") as f:
    for i in range(150000):
        f.write(b": %d:0;cmd-%d --opt %d\n" % (1600000000 + 3 * i, i, random.randint(0, 9)))
with open("s", "wb") as f:
    for i in range(100000):
        f.write(b": %d:0;src-%d\n" % (1600000000 + 4 * i, i))
    for i in range(0, 150000, 3):
        f.write(b": %d:0;cmd-%d --opt %d\n" % (1600000000 + 3 * i, i, 0))
EOF
chmod 600 p.zsh_history s
s0=$(date +%s%N); tool -p p.zsh_history s; s1=$(date +%s%N); ms=$(( (s1 - s0) / 1000000 ))
check "150k-entry primary + 150k-entry source merged in ${ms} ms (< 5000)" bash -c "[[ ${rc} == 0 && ${ms} -lt 5000 ]]"
cd "${W}"

echo
echo "${npass} passed, ${nfail} failed"
(( nfail == 0 ))
