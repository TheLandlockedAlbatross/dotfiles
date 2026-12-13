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
# Prints PASS/FAIL per case and exits non-zero if anything failed. Takes a few minutes (the
# concurrency cases run hundreds of merges, one case waits out a stale zsh lock: 10 s).
# HIST_COMBINE_OLD=<path of an older hist-combine>: each audit reproducer is also run against
# it and reported as "old: fails" (expected) or "old: passes". Disk use stays under ~150 MB.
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
# the real backup directories: listed now and at the end, which must match (nothing here may
# ever make a backup there)
REAL_STATES=("${REAL_HOME}/.local/state/hist-combine")
[[ -n "${XDG_STATE_HOME:-}" ]] && REAL_STATES+=("${XDG_STATE_HOME}/hist-combine")
real_states() { local d; for d in "${REAL_STATES[@]}"; do echo "== ${d}"; ls -A -- "${d}" 2>/dev/null; done; }
REAL_STATE_LIST="$(real_states)"
W="$(mktemp -d -p "${TMPDIR:-/tmp}" hist-combine-test.XXXXXX)" || exit 2
W="$(cd "${W}" && pwd -P)"
case "${W}" in
    "${REAL_HOME}"|"${REAL_HOME}"/*) echo "refusing: test dir ${W} is inside the real HOME"; exit 2 ;;
esac
cleanup() { chmod -R u+rwx "${W}" 2>/dev/null; (( keep )) && echo "kept ${W}" || rm -rf "${W}"; }
trap cleanup EXIT

export HOME="${W}/home"
unset HISTFILE HISTORY_SCOPE HISTORY_SCOPE_ZSH HISTORY_SCOPE_BASH HISTORY_MODE HISTORY_MODE_ZSH \
      HISTORY_MODE_BASH HIST_COMBINE_FAULT HIST_COMBINE_PAUSE HIST_COMBINE_TIMING \
      HIST_COMBINE_KEEP_BACKUPS TLA_HISTFILE TMUX ZDOTDIR PROMPT_COMMAND
export ZDOTDIR="${HOME}"
# backups go to the fake home whatever runs the tool (cases that test XDG_STATE_HOME set
# their own directory inside the test dir)
export XDG_STATE_HOME="${HOME}/.local/state"
mkdir -p "${HOME}/.config/shell"
cp "${TOOL_SRC}" "${HOME}/.config/shell/hist-combine"
cp "${MERGE_SRC}" "${HOME}/.config/shell/hist-merge"
chmod 755 "${HOME}/.config/shell/hist-combine" "${HOME}/.config/shell/hist-merge"
T="${HOME}/.config/shell/hist-combine"
if [[ "${HOME}" == "${REAL_HOME}" || "${HOME}" != "${W}"/* || "${XDG_STATE_HOME}" != "${W}"/* ]]; then
    echo "refusing: HOME or XDG_STATE_HOME is not the fake one"; exit 2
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
tool() { out="$("${TT:-${T}}" "$@" 2>&1)"; rc=$?; }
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
mk s2 'b": 150:0;echo ends\\ \n: 160:0;echo \x83\xbc\x83\xa3\xff\xfe \xc3\xa9 \xe6\x83\xb7\xa5\n: 170:0;crlf\r\n: 180:0;  spaced  \n: 180:0; lead\n: 190:0;ls  -l\n: 190:0;ls -l\n"'
tool -p p2.zsh_history s2
check "zsh: backslash-ending (written as '\\ '), metafied/non-UTF-8, CRLF, blanks byte-exact" \
    is p2.zsh_history 'b": 100:0;a\n: 150:0;echo ends\\ \n: 160:0;echo \x83\xbc\x83\xa3\xff\xfe \xc3\xa9 \xe6\x83\xb7\xa5\n: 170:0;crlf\r\n: 180:0;  spaced  \n: 180:0; lead\n: 190:0;ls  -l\n: 190:0;ls -l\n: 300:0;c\n"'
mk s2b 'b": 170:0;crlf\n"'
tool -p p2.zsh_history s2b
check "zsh: 'crlf\\r' and 'crlf' are different commands (zsh keeps the \\r)" has "1 new"

mk p3.zsh_history 'b": 100:0;a\n"'
mk s3 'b": 200:0;no-newline"'
tool -p p3.zsh_history s3
check "zsh: source whose last line has no newline: taken with a newline (zsh 5.9 reads it), and said" \
    bash -c "[[ ${rc} == 0 ]] && grep -q 'taken, with one added' <<< \"\$0\"" "${out}"
check "... result bytes" is p3.zsh_history 'b": 100:0;a\n: 200:0;no-newline\n"'
mk p3b.zsh_history 'b": 100:0;a\n"'
mk s3b 'b": 300:0;one\n: 200:0;multi\\\nline-no-newline"'
tool -p p3b.zsh_history s3b
check "zsh: unterminated multi-line last entry of a source taken whole" \
    is p3b.zsh_history 'b": 100:0;a\n: 200:0;multi\\\nline-no-newline\n: 300:0;one\n"'
mk s3c 'b": 300:0;one\n: 200:0;cut\\"'
tool -p p3b.zsh_history s3c
check "zsh: unterminated last line ending in a continuation backslash: cut off, skipped" \
    bash -c "grep -q 'skipped its unfinished last entry' <<< \"\$0\" && ! grep -q 'cut' p3b.zsh_history" "${out}"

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
: > empty.zsh_history
tool -p p7.zsh_history empty.zsh_history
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
check "zsh plain source without a history name is refused without --plain" bash -c "[[ ${rc} == 1 ]] && grep -q -- '--plain' <<< \"\$0\"" "${out}"
tool --plain -p p9.zsh_history s9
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
mk s3b 'b"#6\r\nnew \x01ctl \xff\xfe \xc3\xa9\r\n"'
tool -p p3.bash_history s3b
check "bash: CRLF + control byte + non-UTF-8 entry copied byte for byte" is p3.bash_history 'b"#5\nls\n#6\r\nnew \x01ctl \xff\xfe \xc3\xa9\r\n"'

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
check "bash: no-newline last line: kept last in primary byte for byte, taken from a source with a newline" \
    is p8.bash_history 'b"#100\na\n#120\nb\n#200\nc\n#150\npartial"'
check "... and the report says the source's entry was taken" has "taken, with one added"
mk p8b.bash_history 'b"#100\na\n"'
mk s8b 'b"#120\nb\n#200\nmulti\nline"'
tool -p p8b.bash_history s8b
check "bash: unterminated multi-line last entry of a source taken whole" \
    is p8b.bash_history 'b"#100\na\n#120\nb\n#200\nmulti\nline\n"'
mk s8c 'b"#130\nq\n#300"'
tool -p p8b.bash_history s8c
check "bash: a source ending in a timestamp line with no newline and nothing after it: cut off, skipped" \
    bash -c "grep -q 'skipped its unfinished last entry' <<< \"\$0\" && grep -q '1 new' <<< \"\$0\" && ! grep -q '#300' p8b.bash_history" "${out}"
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
tool --plain -p plainprim plainsrc
check "primary with no timestamps and no telling name is refused" bash -c "[[ ${rc} == 1 ]]"
tool -s zsh --plain -p plainprim plainsrc
check "... also with --shell zsh when it is not this shell's HISTFILE (--shell declares only that)" bash -c "[[ ${rc} == 1 ]]"
tool -s zsh --histfile plainprim --plain plainsrc
check "... accepted as this zsh's own HISTFILE (--shell + --histfile, what h passes)" is plainprim 'b"ls\npwd\n"'
mk plainprim 'b"ls\n"'
tool --format zsh --plain -p plainprim plainsrc
check "... and with --format zsh" is plainprim 'b"ls\npwd\n"'
mk zcontent.bash_history 'b": 100:0;zz\n"'
tool -p z.zsh_history zcontent.bash_history
check "content never switches a named file's format (zsh content named bash_history is refused)" bash -c "[[ ${rc} == 1 ]] && grep -q 'declared a bash history' <<< \"\$0\"" "${out}"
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
tool --format zsh -p B A
tool --format zsh -p A2 B2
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
for point in after-temp after-backup in-lock before-rename; do
    mk p.zsh_history 'b": 100:0;a\n"'; hp="$(h256 p.zsh_history)"; ip="$(stat -c %i p.zsh_history)"
    HIST_COMBINE_FAULT="${point}" "${T}" -p p.zsh_history s >/dev/null 2>&1; rc=$?
    check "killed (SIGKILL) ${point}: primary byte-identical, same inode" \
        bash -c "[[ ${rc} == 137 && \$(sha256sum p.zsh_history | cut -c1-64) == ${hp} && \$(stat -c %i p.zsh_history) == ${ip} ]]"
    case "${point}" in
        after-*) check "killed ${point} (no lock taken yet): no lock and no temp file left (O_TMPFILE)" \
                     bash -c "[[ ! -e p.zsh_history.LOCK ]] && ! ls -A | grep -q 'hist-combine'" ;;
        in-lock) check "killed in-lock: the lock is left (zsh honours it 10 s), no temp file" \
                     bash -c "[[ -L p.zsh_history.LOCK ]] && ! ls -A | grep -q 'hist-combine'" ;;
        before-rename) check "killed between naming the temp file and the rename: lock and named temp left" \
                     bash -c "[[ -L p.zsh_history.LOCK ]] && ls -A | grep -q 'hist-combine-.*\.tmp'" ;;
    esac
    rm -f p.zsh_history.LOCK
done
left="$(ls -A | grep 'hist-combine-.*\.tmp')"
tool -p p.zsh_history s
check "next run merges and leaves the dead run's temp file alone (not its own)" bash -c "[[ ${rc} == 0 && -e '${left}' ]]"
rm -f "${left}"
mk p.zsh_history 'b": 100:0;a\n"'
HIST_COMBINE_FAULT=in-lock "${T}" -p p.zsh_history s >/dev/null 2>&1
check "killed inside the locked step: primary untouched, lock left behind (stale)" \
    bash -c "[[ -L p.zsh_history.LOCK ]] && [[ \"\$(cat p.zsh_history)\" == ': 100:0;a' ]]"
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
mk unnamed 'b"#5\na\n"'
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
HISTFILE=relhist; h m ${W}/sz/zsrc > ${W}/sz/out5 2>&1; HISTFILE=${W}/home/.zsh_history
h m -p ${W}/sz/unnamed ${W}/sz/zsrc > ${W}/sz/out6 2>&1; echo "rc=\$?" >> ${W}/sz/out6
h m --format zsh -p ${W}/sz/unnamed ${W}/sz/zsrc > ${W}/sz/out7 2>&1; echo "rc=\$?" >> ${W}/sz/out7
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
check "zsh: h m -p into an unnamed primary is refused (asks for --format); h m --format zsh passes it through" \
    bash -c "grep -q -- '--format zsh or --format bash' out6 && grep -q 'rc=1' out6 && grep -q 'rc=0' out7 && grep -q 'src-late' unnamed && head -1 unnamed | grep -qx '#5'"
check "zsh: relative HISTFILE refused, nothing created in the current directory" bash -c "grep -q 'relative path' out5 && [[ ! -e relhist ]]"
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
mk unnamed 'b"#7\nu\n"'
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
HISTFILE=relhist; h m ${W}/sb/bsrc > ${W}/sb/out5 2>&1; HISTFILE=${W}/home/.bash_history
h m -p ${W}/sb/unnamed ${W}/sb/bsrc > ${W}/sb/out6 2>&1; echo "rc=\$?" >> ${W}/sb/out6
h m --format bash -p ${W}/sb/unnamed ${W}/sb/bsrc > ${W}/sb/out7 2>&1; echo "rc=\$?" >> ${W}/sb/out7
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
check "bash: h m -p into an unnamed primary is refused (asks for --format); h m --format bash passes it through" \
    bash -c "grep -q -- '--format zsh or --format bash' out6 && grep -q 'rc=1' out6 && grep -q 'rc=0' out7 && grep -q 'src-late' unnamed"
check "bash: relative HISTFILE refused, nothing created in the current directory" bash -c "grep -q 'relative path' out5 && [[ ! -e relhist ]]"
check "bash: on disk after exit every entry is there exactly once" python3 - "${HOME}/.bash_history" <<'EOF'
import sys, collections
lines = [l for l in open(sys.argv[1], "rb").read().decode().splitlines() if not (l.startswith("#") and l[1:2].isdigit())]
c = collections.Counter(lines)
want = ["old-one", "src-mid", "old-two", "src-late", "echo typed-after > /dev/null"]
sys.exit(0 if all(c[w] == 1 for w in want) and max(c.values()) == 1 else 1)
EOF
cd "${W}"

####################################################################################################
echo "== other running shells after a merge (what h merge --help says)"
mkdir -p os && cd os
# 9: another bash on the same file, PROMPT_COMMAND 'history -a; history -n' as history.bash sets
# it; a merge adds 5 entries; history -n then reads the file's last 5 entries again
other_bash() {   # other_bash histappend|nohistappend: prints "MEM FILE" duplicate counts
    python3 -c '
with open("F.bash_history", "wb") as f:
    for i in range(20): f.write(b"#%d\nold-%d\n" % (1000 + i, i))
with open("src", "wb") as f:
    for i in range(5): f.write(b"#%d\nsrc-%d\n" % (500 + i, i))'
    chmod 600 F.bash_history src
    HISTFILE="${W}/os/F.bash_history" bash --norc --noprofile -c "
        [[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99
        HISTTIMEFORMAT='%s '; HISTSIZE=100000; HISTFILESIZE=100000; HISTCONTROL=ignoreboth:erasedups; set -o history
        $([[ $1 == histappend ]] && echo 'shopt -s histappend')
        history -c; history -r \"\$HISTFILE\"
        history -s typed-1; history -a; history -n
        '${T}' -p \"\$HISTFILE\" src > /dev/null || exit 98
        history -s typed-2; history -a; history -n
        echo \$(history | sed 's/^ *[0-9]* *[0-9]* //' | sort | uniq -d | wc -l)
        history -a
    " > mem.count
    echo "$(cat mem.count) $(grep -v '^#' F.bash_history | sort | uniq -d | wc -l)"
}
r="$(other_bash histappend)"
check "9: other bash with histappend + 'history -a; history -n': the 5 re-read entries twice in memory, file right (${r})" \
    bash -c "[[ '${r}' == '5 0' ]]"
r="$(other_bash nohistappend)"
check "9: ... without histappend the re-read entries reach the file again (${r})" bash -c "[[ '${r}' == 5\ [1-9]* ]]"

# 10: the shell that ran h merge, zsh with share_history; with and without hist_ignore_all_dups
zshare() {   # zshare OPTS: prints the number of times the h m line is in memory, and doubled others
    mk "${HOME}/.zsh_history" 'b": 100:0;old-a\n: 200:0;old-b\n"'
    mk zs.zsh_history 'b": 150:0;src-x\n"'
    cat > share.zsh <<EOF
[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99
unset HISTORY_SCOPE HISTORY_SCOPE_ZSH; source '${RCZ}'
[[ \$HISTFILE == ${W}/home/.zsh_history ]] || exit 98
PS1=; setopt rcs no_prompt_cr no_prompt_sp
$1
echo first-cmd > /dev/null
h m ${W}/os/zs.zsh_history > /dev/null
fc -ln 1 > ${W}/os/mem
EOF
    HISTFILE="${HOME}/.zsh_history" zsh -f -i < share.zsh > /dev/null 2>&1
    echo "$(grep -c '^h m ' mem) $(grep -v '^h m ' mem | sort | uniq -d | wc -l)"
}
r="$(zshare ':')"
check "10: zsh with history.zsh's options (share_history, hist_ignore_all_dups): nothing twice after h m (${r})" \
    bash -c "[[ '${r}' == '1 0' ]]"
r="$(zshare 'unsetopt hist_ignore_all_dups')"
check "10: share_history without hist_ignore_all_dups: h m line three times, recent lines twice (${r})" \
    bash -c "[[ '${r}' == 3\ [1-9]* ]]"
r="$(zshare 'unsetopt hist_ignore_all_dups share_history')"
check "10: neither: h m line twice, nothing else (${r})" bash -c "[[ '${r}' == '2 0' ]]"
mk p.zsh_history 'b": 100:0;a\n"'
mk s.zsh_history 'b": foo\n: 50:0;b\n"'
tool -p p.zsh_history s.zsh_history
check "10: a stray ': foo' line is time 0 here (first), as the help says" is p.zsh_history 'b": foo\n: 50:0;b\n: 100:0;a\n"'
cd "${W}"

####################################################################################################
echo "== audit reproducers and fixes"
mkdir -p au && cd au
OLD="${HIST_COMBINE_OLD:-}"
# repro NAME FUNC: FUNC runs in a fresh directory with TT set to the tool under test and returns
# 0 when the behaviour is right. With HIST_COMBINE_OLD it also runs against the old tool.
repro() {
    local name="$1" fn="$2" d
    d="$(mktemp -d -p "${W}/au" r.XXXX)"
    if ( cd "${d}" && TT="${T}" "${fn}" ) > "${d}.log" 2>&1; then pass "${name}"; else fail "${name}"; sed 's/^/      | /' "${d}.log" | head -5; fi
    if [[ -n "${OLD}" ]]; then
        d="$(mktemp -d -p "${W}/au" o.XXXX)"
        if ( cd "${d}" && TT="${OLD}" "${fn}" ) > /dev/null 2>&1; then echo "      old: passes too"; else echo "      old: fails (reproduced)"; fi
    fi
    rm -rf "${W}"/au/r.* "${W}"/au/o.* "${HOME}/.local/state/hist-combine"
}
unchanged() { [[ "$(h256 "$1")" == "$2" ]]; }

r1a() {
    mk m4.bash_history 'b"#100\nfor x in 1\ndo echo \\\n#200\nls\n#300\ncat <<E\n: 1700000000:0;a\n: 1700000001:0;b\n: 1700000002:0;c\n: 1700000003:0;d\nE\n"'
    cp m4.bash_history orig; local h; h="$(h256 orig)"
    mk m4plain 'b"pwd\n"'
    tool --shell bash -p m4.bash_history m4plain
    unchanged m4.bash_history "${h}" || return 1
    mk m4ts 'b"#50\npwd\n"'
    tool --shell bash -p m4.bash_history m4ts
    [[ ${rc} == 0 ]] && has "(bash, by its name" && python3 -c 'import sys; sys.exit(0 if open("m4.bash_history","rb").read() == b"#50\npwd\n" + open("orig","rb").read() else 1)'
}
repro "1a: bash file with zsh-looking heredoc lines stays bash (heredoc kept whole)" r1a
r1b() {
    mk z1.zsh_history 'b"echo a \\\n#1 b\\\nc\nls\n"'; local h; h="$(h256 z1.zsh_history)"
    mk z1src 'b"pwd\n"'
    tool --shell zsh -p z1.zsh_history z1src
    unchanged z1.zsh_history "${h}" || return 1
    [[ "${TT}" == "${T}" ]] || return 1
    tool --plain --shell zsh -p z1.zsh_history z1src
    [[ ${rc} == 0 ]] && has "(zsh, by its name" && is z1.zsh_history 'b"echo a \\\n#1 b\\\nc\nls\npwd\n"'
}
repro "1b: zsh file with a '#1 b' continuation line stays zsh (entries not rejoined)" r1b
r1c() {
    mk p.zsh_history 'b"#5\na\n#1\nb\n"'; local h; h="$(h256 p.zsh_history)"
    mk s.zsh_history 'b"#9\nc\n"'
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}" && has "declared a zsh history"
}
repro "1c: a file named zsh_history with bash content is refused, never read as bash" r1c
r1d() {
    mk p.bash_history 'b": 100:0;a\n: 200:0;b\n"'; local h; h="$(h256 p.bash_history)"
    mk s.bash_history 'b"#9\nc\n"'
    tool -p p.bash_history s.bash_history
    [[ ${rc} == 1 ]] && unchanged p.bash_history "${h}"
}
repro "1d: misnamed the other way (zsh content named bash_history) is refused" r1d
r1e() {
    mk mixed 'b": 100:0;a\n#200\nb\n"'
    mk p.zsh_history 'b": 1:0;x\n"'; local h; h="$(h256 p.zsh_history)"
    tool -p p.zsh_history mixed
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}" && has "evidence for both"
}
repro "1e: an unnamed file with strong evidence for both shells is refused" r1e
r1f() {
    mk p.zsh_history 'b": 100:0;a\n: 200:0;b\n#5\n"'
    mk s 'b": 150:0;c\n"'
    tool -p p.zsh_history s
    [[ ${rc} == 0 ]] && is p.zsh_history 'b"#5\n: 100:0;a\n: 150:0;c\n: 200:0;b\n"'
}
repro "1f: a declared zsh file with more zsh than bash evidence is accepted ('#5' is a plain entry)" r1f
r2() {
    mk p.zsh_history 'b": 100:0;a\n: 300:0;c\n"'; local h; h="$(h256 p.zsh_history)"
    mk notes.txt 'b"line one\n\x00\x01binary\nthird\n"'
    tool --shell zsh -p p.zsh_history notes.txt
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}" && has "NUL"
}
repro "2a: a source with a NUL byte (not a history file) is refused" r2
r2b() {
    mk p.zsh_history 'b": 100:0;a\n"'; local h; h="$(h256 p.zsh_history)"
    mk nulsrc 'b": 200:0;nul\x00x\n"'
    tool --shell zsh -p p.zsh_history nulsrc
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}"
}
repro "2b: a zsh-looking source with a NUL byte is refused" r2b
r2c() {
    mk p.zsh_history 'b": 100:0;a\n"'; local h; h="$(h256 p.zsh_history)"
    mk notes.txt 'b"line one\nthird\n"'
    tool --shell zsh -p p.zsh_history notes.txt
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}" && has "--plain" || return 1
    [[ "${TT}" == "${T}" ]] || return 1
    tool --plain -p p.zsh_history notes.txt
    [[ ${rc} == 0 ]] && is p.zsh_history 'b"line one\nthird\n: 100:0;a\n"'
}
repro "2c: an unnamed source without timestamps needs --plain (then read as the primary's shell)" r2c
r2d() {
    mk p.zsh_history 'b": 100:0;a\n: 1\x00:0;b\n"'; local h; h="$(h256 p.zsh_history)"
    mk s 'b": 200:0;c\n"'
    tool -p p.zsh_history s
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}" || return 1
    has "tr -d" || return 1
    mk p.zsh_history 'b": 100:0;a\n"'; h="$(h256 p.zsh_history)"
    mk ctl 'bytes(range(1,32))*40'
    tool --plain -p p.zsh_history ctl
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}" && has "binary"
}
repro "2d: a primary with a NUL byte is refused (with the tr -d hint); an unnamed --plain file that looks binary too" r2d
r2e() {
    # control bytes are no reason to refuse a declared or timestamped file (the old rule did)
    local junk='b"".join(b"\x1b[%dm\x01\x02\x03\x04\x05\x06\x07\x08 " % i for i in range(30))'
    mk p.zsh_history "b\": 100:0;a\n: 150:0;\" + ${junk} + b\"\n\""
    mk s.zsh_history "b\": 200:0;\" + ${junk} + b\"\n\""
    cp p.zsh_history p.orig; cp s.zsh_history s.orig
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 0 ]] || return 1
    python3 -c 'import sys; sys.exit(0 if open("p.zsh_history","rb").read() == open("p.orig","rb").read() + open("s.orig","rb").read() else 1)' || return 1
    mk b.bash_history "b\"#100\n\" + ${junk} + b\"\n\""
    mk t "b\"#200\n\" + ${junk} + b\"\n\""
    tool -p b.bash_history t
    [[ ${rc} == 0 ]] && grep -q '#200' b.bash_history
}
repro "2e: declared or timestamped files full of control bytes (escape colours, ^A..^H) are merged" r2e
r5() {
    mk p.zsh_history 'b": 100:0;a\n"'
    mk s.zsh_history 'b": 5:0;r\n: 5:0;r\n"'
    tool -p p.zsh_history s.zsh_history
    is p.zsh_history 'b": 5:0;r\n: 5:0;r\n: 100:0;a\n"' || return 1
    mk q.zsh_history 'b": 100:0;a\n"'
    mk t.zsh_history 'b": 7:0;t\n"'
    tool -p q.zsh_history t.zsh_history t.zsh_history
    is q.zsh_history 'b": 7:0;t\n: 100:0;a\n"' || return 1
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 0 ]] && has "nothing new"
}
repro "5: repeats inside one source are kept; the same file twice adds one copy; idempotent" r5
r8() {
    mk p.bash_history 'b"#414\n: 5:0;y\n\n"'; local h; h="$(h256 p.bash_history)"
    mk s.bash_history 'b"x\n"'
    tool -p p.bash_history s.bash_history
    [[ ${rc} == 1 ]] && unchanged p.bash_history "${h}" || return 1
    mk q.bash_history 'b"#414\na\n\n#415\nb\n"'
    mk t.bash_history 'b"#416\nc\n#414\na\n"'
    tool -p q.bash_history t.bash_history
    is q.bash_history 'b"#414\na\n\n#414\na\n#415\nb\n#416\nc\n"'
}
repro "8a: bash blank lines after a command are part of it (key and split check)" r8
r8z() {
    mk p.zsh_history 'b"a\n"'
    mk s 'b"a\n\nb\n"'
    tool --plain -p p.zsh_history s
    [[ ${rc} == 0 ]] && is p.zsh_history 'b"a\n\nb\n"'
}
repro "8b: a zsh blank line is an empty entry of its own (does not vanish with a duplicate)" r8z
r11() {
    mk p.zsh_history 'b": 100:0;a\n: 600;foo\n"'
    mk s.zsh_history 'b": 0100:0;oct\n: 0x10:0;hex\n: 50:0;dec\n: 600;bar\n"'
    tool -p p.zsh_history s.zsh_history
    is p.zsh_history 'b": 0x10:0;hex\n: 50:0;dec\n: 0100:0;oct\n: 100:0;a\n: 600;foo\n"' || return 1
    mk t.zsh_history 'b": 64:5;oct\n"'
    tool -p p.zsh_history t.zsh_history
    has "nothing new" || return 1
    mk u.zsh_history 'b": 99999999999999999999:0;huge\n"'
    tool -p p.zsh_history u.zsh_history
    [[ ${rc} == 1 ]]
}
repro "11: zsh timestamps read as zsh does (octal 0100 = 64, hex, ': 600;x' has no command)" r11
r12() {
    mk p.zsh_history 'b": 100:0;a\n"'; chmod 400 p.zsh_history; local h; h="$(h256 p.zsh_history)"
    mk s.zsh_history 'b": 5:0;r\n"'
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}" && [[ "$(stat -c %a p.zsh_history)" == 400 ]]
}
repro "12: a read-only (0400) primary is refused" r12
r13() {
    mk p.zsh_history 'b": 100:0;a\n"'
    mk $'we\nird\e[31m.zsh_history' 'b": 5:0;r\n"'
    tool -p p.zsh_history $'we\nird\e[31m.zsh_history'
    [[ ${rc} == 0 ]] && has 'we\x0aird\x1b[31m.zsh_history: 1 read' && ! grep -q $'\e' <<< "${out}"
}
repro "13: file names with control characters are printed escaped" r13
r9() {
    mk p.zsh_history 'b": 100:0;a\n"'
    mk s.zsh_history 'b": 5:0;r\n"'
    mk victim 'b"keep me\n"'
    mk .p.zsh_history.hist-combine-decoy.tmp 'b"decoy\n"'
    ln -s victim .p.zsh_history.hist-combine-link.tmp
    local i
    for i in $(seq 1 5); do ln -s victim ".p.zsh_history.hist-combine-$(( $$ + i )).tmp"; done
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 0 ]] && is victim 'b"keep me\n"' && is .p.zsh_history.hist-combine-decoy.tmp 'b"decoy\n"' \
        && [[ -L .p.zsh_history.hist-combine-link.tmp ]] && [[ $(ls -A | grep -c 'hist-combine') == 7 ]]
}
repro "9: temp file is random and O_EXCL; files with look-alike names are never touched" r9
r6() {
    local st="${PWD}/state" i
    mkdir -p "${st}/hist-combine"
    mk p.zsh_history 'b": 100:0;a\n"'
    local stem; stem="$(python3 -c 'import os,sys,urllib.parse; print(urllib.parse.quote(os.path.realpath(sys.argv[1]), safe=""))' p.zsh_history)"
    mk "${st}/hist-combine/unrelated" 'b"x"'
    mk "${st}/hist-combine/${stem}x.20200101-000000" 'b"x"'
    mk "${st}/hist-combine/${stem}.20200101-000000.notes" 'b"x"'
    ln -s "${PWD}/p.zsh_history" "${st}/hist-combine/${stem}.20000101-000000"
    for i in $(seq 1 13); do
        printf ': %d:0;n%d\n' "$((200 + i))" "${i}" > "s${i}"
        XDG_STATE_HOME="${st}" "${TT}" -p p.zsh_history "s${i}" > /dev/null 2>&1 || return 1
    done
    [[ $(ls "${st}/hist-combine" | grep -c -E "^${stem}\.[0-9]{8}-[0-9]{6}Z?(\.[0-9]+)?\$") == 11 ]] || return 1  # 10 + the symlink decoy
    [[ -e "${st}/hist-combine/unrelated" && -e "${st}/hist-combine/${stem}x.20200101-000000" && -e "${st}/hist-combine/${stem}.20200101-000000.notes" && -L "${st}/hist-combine/${stem}.20000101-000000" ]] || return 1
    printf ': 300:0;k\n' > sk
    XDG_STATE_HOME="${st}" "${TT}" --keep-backups 3 -p p.zsh_history sk > /dev/null 2>&1 || return 1
    [[ $(find "${st}/hist-combine" -type f -name "${stem}.2*" | grep -c -E "/${stem}\.[0-9]{8}-[0-9]{6}Z?(\.[0-9]+)?\$") == 3 ]] || return 1
    printf ': 301:0;k2\n' > sk2
    HIST_COMBINE_KEEP_BACKUPS=0 XDG_STATE_HOME="${st}" "${TT}" -p p.zsh_history sk2 > /dev/null 2>&1
    [[ $? == 2 ]]
}
repro "6: backups pruned to the newest 10 per primary (--keep-backups, env; 0 refused); others untouched" r6
r4() {
    python3 -c '
with open("p.zsh_history","wb") as f:
    for i in range(60000): f.write(b": %d:0;base-%d some words here\n" % (1000 + i, i))'
    chmod 600 p.zsh_history
    local i ok=0
    for i in $(seq 1 10); do
        printf ': %d:0;one-%d\n' "$((900000 + i))" "${i}" > "a${i}"
        printf ': %d:0;two-%d\n' "$((900000 + i))" "${i}" > "b${i}"
        "${TT}" -p p.zsh_history "a${i}" > oa 2>&1 & local pa=$!
        "${TT}" -p p.zsh_history "b${i}" > ob 2>&1 & local pb=$!
        wait "${pa}"; local ra=$?; wait "${pb}"; local rb=$?
        [[ ${ra} == 0 && ${rb} == 0 ]] && grep -q "one-${i}\$" p.zsh_history && grep -q "two-${i}\$" p.zsh_history && ok=$((ok + 1))
        rm -rf "${HOME}/.local/state/hist-combine"
    done
    echo "two-at-once rounds fully merged: ${ok}/10"
    [[ ${ok} == 10 ]]
}
repro "4: two merges into one primary at the same time both succeed and both land (10 rounds)" r4
r16() {
    mk p.zsh_history 'b": 100:0;a\n"'
    mk s.zsh_history 'b": 5:0;r\n"'
    python3 - p.zsh_history <<'EOF' &
import os, sys, time
fd = os.open(sys.argv[1], os.O_WRONLY | os.O_APPEND)
ino = os.fstat(fd).st_ino
end = time.time() + 10
while time.time() < end:
    try:
        if os.stat(sys.argv[1]).st_ino != ino:
            break
    except FileNotFoundError:
        pass
    time.sleep(0.001)
time.sleep(0.05)
os.write(fd, b": 7:0;late-line\n")
EOF
    local wp=$!
    sleep 0.3
    tool -p p.zsh_history s.zsh_history
    wait "${wp}"
    [[ ${rc} == 0 ]] && grep -q 'late-line' p.zsh_history
}
repro "16: a write to the old file 50 ms after the rename (bash-style, open fd) is carried over" r16

# ---- round 2 ----
q1() {
    mk p.zsh_history 'b": 100:0;a\n"'
    mk s.zsh_history 'b": 200:0;b\n: 300:0;open"'
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 0 ]] && is p.zsh_history 'b": 100:0;a\n: 200:0;b\n: 300:0;open\n"' && has "taken, with one added" || return 1
    mk p.bash_history 'b"#100\na\n"'
    mk s.bash_history 'b"#200\nb\n#300\nopen"'
    tool -p p.bash_history s.bash_history
    [[ ${rc} == 0 ]] && is p.bash_history 'b"#100\na\n#200\nb\n#300\nopen\n"' || return 1
    mk q.bash_history 'b"#100\na\n#150\nprimary-open"'
    mk t.bash_history 'b"#200\nb\n"'
    tool -p q.bash_history t.bash_history
    is q.bash_history 'b"#100\na\n#200\nb\n#150\nprimary-open"'
}
repro "R2-1: an unterminated last entry of a source is taken in both shells (said); the primary's stays as is" q1
q3a() {
    mk p.zsh_history 'b"ls\npwd\n#1700000000\nmake\n"'
    mk s.zsh_history 'b": 5:0;x\n"'
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 0 ]] && is p.zsh_history 'b"ls\npwd\n#1700000000\nmake\n: 5:0;x\n"' || return 1
    mk q.zsh_history 'b": 1:0;y\n"'
    tool -p q.zsh_history p.zsh_history
    [[ ${rc} == 0 ]]
}
repro "R2-3a: a plain zsh file with one '#1700000000' line stays zsh (as primary and as source)" q3a
q3b() {
    mk p.bash_history 'b"ls\n: 1700000000:0;x\npwd\n"'
    mk s.bash_history 'b"#5\ny\n"'
    tool -p p.bash_history s.bash_history
    [[ ${rc} == 0 ]] && is p.bash_history 'b"ls\n: 1700000000:0;x\npwd\n#5\ny\n"'
}
repro "R2-3b: a plain bash file with one ': N:N;' line stays bash" q3b
q3c() {
    mk p.zsh_history 'b": 1700000000:0;ls\npwd\n#1\n#2\nmake\nvim\n"'
    mk s.zsh_history 'b": 5:0;x\n"'
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 0 ]] || return 1
    mk q.zsh_history 'b": 1700000000:0;ls\n#1\n#2\n"'
    tool -p q.zsh_history s.zsh_history
    [[ ${rc} == 0 ]]
}
repro "R2-3c: an extended zsh file with 1 timestamp and 2 '#N' lines stays zsh" q3c
q3d() {
    mk p.bash_history 'b"#1700000000\nls\n- cmd: foo\n- cmd: bar\n"'
    mk s.bash_history 'b"#5\ny\n"'
    tool -p p.bash_history s.bash_history
    [[ ${rc} == 0 ]] || return 1
    mk q.bash_history 'b"#1700000000\ncat <<Y\n- cmd: foo\n  when: 5\n- cmd: bar\n  when: 6\nY\n"'
    tool -p q.bash_history s.bash_history
    [[ ${rc} == 0 ]]
}
repro "R2-3d: a bash file with 1 timestamp and '- cmd:' lines (also yaml inside a multi-line entry) stays bash" q3d
q3e() {
    python3 -c '
with open("e", "wb") as f:
    for i in range(12): f.write(b"#%d\ncmd%d\n" % (1700000000 + i, i))
    f.write(b": 1700000100:0;odd\n: 1700000101:0;odd2\n")'
    mk p.bash_history 'b"#1\nq\n"'
    tool -p p.bash_history e
    [[ ${rc} == 0 ]] && has "e: 12 read, 12 new" && grep -q '^: 1700000101:0;odd2$' p.bash_history || return 1
    mk f2 'b"#1\na\n#2\nb\n: 3:0;c\n"'
    tool -p p.bash_history f2
    [[ ${rc} == 1 ]] && has "evidence for both"
}
repro "R2-3e: an unnamed source with 12 '#N' and 2 ': N:N;' lines is bash (5:1 and 3 lines); 2 against 1 is refused" q3e
q3f() {
    mk m4.bash_history 'b"#100\nfor x in 1\ndo echo \\\n#200\nls\n#300\ncat <<E\n: 1700000000:0;a\n: 1700000001:0;b\n: 1700000002:0;c\n: 1700000003:0;d\nE\n"'
    mk z1.zsh_history 'b"echo a \\\n#1 b\\\nc\nls\n"'
    mk m4s 'b"#50\npwd\n"'
    mk z1s 'b": 50:0;pwd\n"'
    tool -p m4.bash_history m4s
    [[ ${rc} == 0 ]] || return 1
    tool -p z1.zsh_history z1s
    [[ ${rc} == 0 ]] || return 1
    mk p.zsh_history 'b"#5\na\n#1\nb\n"'; local h; h="$(h256 p.zsh_history)"
    tool -p p.zsh_history z1s
    [[ ${rc} == 1 ]] && unchanged p.zsh_history "${h}" && has "reads as bash" || return 1
    mk f.bash_history 'b"ls\n#1700000000\npwd\n- cmd: a\n  when: 5\n- cmd: b\n  when: 6\n"'; h="$(h256 f.bash_history)"
    tool -p f.bash_history m4s
    [[ ${rc} == 1 ]] && unchanged f.bash_history "${h}" && has "reads as fish"
}
repro "R2-3f: m4.bash_history and z1.zsh_history still merge; '#5 a #1 b' named zsh and a mostly-fish file are refused" q3f
q4() {
    mk fr4.bash_history 'b"\n#12\n"'
    mk frs 'b"b\n"'
    tool --plain -p fr4.bash_history frs
    [[ ${rc} == 0 ]] && is fr4.bash_history 'b"b\n\n#12\n"' || return 1
    mk fr5.bash_history 'b"\n\n"'
    tool --plain -p fr5.bash_history frs
    [[ ${rc} == 0 ]] && is fr5.bash_history 'b"b\n\n\n"' || return 1
    mk fr6.zsh_history 'b"\n\n"'
    tool --plain -p fr6.zsh_history frs
    [[ ${rc} == 0 ]] && is fr6.zsh_history 'b"\n\nb\n"'
}
repro "R2-4: read-back compares what the shell loads ('\\n#12\\n' and '\\n\\n' primaries are not refused)" q4
q5() {
    mk p.zsh_history 'b": 100:0;a\n"'
    mk s.zsh_history 'b": 5:0;r\n"'
    mk .p.zsh_history.hist-combine-abc123.tmp 'b"old dead temp\n"'
    mk .p.zsh_history.hist-combine-fresh1.tmp 'b"young temp\n"'
    mk .p.zsh_history.hist-combine-loose9.tmp 'b"0644\n"'; chmod 644 .p.zsh_history.hist-combine-loose9.tmp
    mk victim 'b"keep me\n"'; touch -d '-1 hour' victim
    ln -s victim .p.zsh_history.hist-combine-link77.tmp
    mk .q.zsh_history.hist-combine-other1.tmp 'b"another primary\n"'
    mk .p.zsh_history.hist-combine-two22.tmp 'b"two links\n"'; ln .p.zsh_history.hist-combine-two22.tmp twolinks
    touch -h -d '-20 minutes' .p.zsh_history.hist-combine-abc123.tmp .p.zsh_history.hist-combine-loose9.tmp \
        .p.zsh_history.hist-combine-link77.tmp .q.zsh_history.hist-combine-other1.tmp .p.zsh_history.hist-combine-two22.tmp
    tool -n -p p.zsh_history s.zsh_history
    [[ -e .p.zsh_history.hist-combine-abc123.tmp ]] || return 1          # a dry run removes nothing
    tool -p p.zsh_history s.zsh_history
    [[ ${rc} == 0 ]] && has "removed 1 temp file" && [[ ! -e .p.zsh_history.hist-combine-abc123.tmp ]] \
        && [[ -e .p.zsh_history.hist-combine-fresh1.tmp && -e .p.zsh_history.hist-combine-loose9.tmp ]] \
        && [[ -L .p.zsh_history.hist-combine-link77.tmp ]] && is victim 'b"keep me\n"' \
        && [[ -e .q.zsh_history.hist-combine-other1.tmp && -e .p.zsh_history.hist-combine-two22.tmp ]]
}
repro "R2-5: a dead run's temp file (regular, ours, 0600, one link, older than 10 min, this primary's) is removed; nothing else" q5
q6() {
    mk p.zsh_history 'b": 100:0;a\n"'
    mk s.zsh_history 'b": 5:0;b\n: 6:0;c\n"'
    "${TT}" -p p.zsh_history s.zsh_history 2> err | (exec 0<&-; sleep 0.5)
    local r=${PIPESTATUS[0]}
    echo "closed pipe: exit ${r}"
    [[ ${r} == 0 ]] && [[ ! -s err ]] && is p.zsh_history 'b": 5:0;b\n: 6:0;c\n: 100:0;a\n"' || return 1
    mk p.zsh_history 'b": 100:0;a\n"'
    "${TT}" -p p.zsh_history s.zsh_history >&- 2> err
    r=$?; echo "closed stdout: exit ${r}"
    [[ ${r} == 0 ]] && [[ ! -s err ]] && is p.zsh_history 'b": 5:0;b\n: 6:0;c\n: 100:0;a\n"' || return 1
    mk p.zsh_history 'b": 100:0;a\n"'
    "${TT}" -p p.zsh_history s.zsh_history > /dev/full 2> err
    r=$?; echo "full stdout: exit ${r}"
    [[ ${r} == 0 ]] && [[ ! -s err ]] && is p.zsh_history 'b": 5:0;b\n: 6:0;c\n: 100:0;a\n"' || return 1
    mk p.zsh_history 'b": 100:0;a\n"'; mk bad.zsh_history 'b"#5\na\n#6\nb\n"'
    "${TT}" -p p.zsh_history bad.zsh_history | (exec 0<&-; sleep 0.3)
    [[ ${PIPESTATUS[0]} == 1 ]]
}
repro "R2-6: a closed or full stdout changes neither the merge nor the exit status (0 merged, 1 refused)" q6
q7() {
    local st="${PWD}/state"; mkdir -p "${st}"
    mk p.zsh_history 'b": 100:0;a\n"'
    local i
    for i in 1 2 3; do printf ': %d:0;s%d\n' "${i}" "${i}" > "s${i}"; XDG_STATE_HOME="${st}" "${TT}" -p p.zsh_history "s${i}" > /dev/null 2>&1 || return 1; done
    [[ $(ls "${st}/hist-combine" | wc -l) == 3 ]] || return 1
    mk s.zsh_history 'b": 50:0;r\n"'
    python3 - p.zsh_history <<'EOF' &
import os, sys, time
fd = os.open(sys.argv[1], os.O_WRONLY | os.O_APPEND)
ino = os.fstat(fd).st_ino
end = time.time() + 10
while time.time() < end:
    try:
        if os.stat(sys.argv[1]).st_ino != ino:
            break
    except FileNotFoundError:
        pass
    time.sleep(0.001)
time.sleep(0.05)
os.write(fd, b": 7:0;late-line\n")
EOF
    local wp=$!
    sleep 0.3
    out="$(HIST_COMBINE_FAULT=error:dir-sync XDG_STATE_HOME="${st}" "${TT}" --keep-backups 1 -p p.zsh_history s.zsh_history 2>&1)"; rc=$?
    wait "${wp}"
    echo "${out}"
    [[ ${rc} == 3 ]] && has "merged and written, but then syncing the directory" && grep -q 'late-line' p.zsh_history \
        && grep -q ';r$' p.zsh_history && [[ $(ls "${st}/hist-combine" | wc -l) == 1 ]]
}
repro "R2-7: a failure after the rename (exit 3) still copies late appends and prunes the backups" q7
q8() {
    local st="${PWD}/state"; mkdir -p "${st}"
    local d; d="$(printf 'dir-\xff\xfe-x')"; mkdir "${d}"
    mk "${d}/p.zsh_history" 'b": 100:0;a\n"'
    mk s.zsh_history 'b": 5:0;r\n"'
    out="$(XDG_STATE_HOME="${st}" "${TT}" -p "${d}/p.zsh_history" s.zsh_history 2>&1)"; rc=$?
    echo "${out}" | tail -3
    [[ ${rc} == 0 ]] && ! has "Traceback" || return 1
    ls "${st}/hist-combine" | grep -q -E '%FF%FE-x%2Fp\.zsh_history\.[0-9]{8}-[0-9]{6}Z$' || return 1
    local stamp; stamp="$(ls "${st}/hist-combine" | sed -E 's/.*\.([0-9]{8}-[0-9]{4})[0-9]{2}Z$/\1/')"
    [[ "${stamp}" == "$(date -u +%Y%m%d-%H%M)" || "${stamp}" == "$(date -u -d '-1 min' +%Y%m%d-%H%M)" ]] || return 1
    rm -rf "${st}/hist-combine"
    local long="l$(printf 'o%.0s' $(seq 1 200))ng"; mkdir -p "${long}/${long}"
    mk "${long}/${long}/p.zsh_history" 'b": 100:0;a\n"'
    local i
    for i in 1 2 3 4; do
        printf ': %d:0;n%d\n' "$((200 + i))" "${i}" > "s${i}"
        XDG_STATE_HOME="${st}" "${TT}" --keep-backups 2 -p "${long}/${long}/p.zsh_history" "s${i}" > o 2>&1 || { cat o; return 1; }
    done
    ls "${st}/hist-combine"
    [[ $(ls "${st}/hist-combine" | grep -c -E '^h-[0-9a-f]{32}-p\.zsh_history\.[0-9]{8}-[0-9]{6}Z(\.[0-9]+)?$') == 2 ]] \
        && [[ $(ls "${st}/hist-combine" | wc -l) == 2 ]]
}
repro "R2-8: backup names from the path bytes (non-UTF-8 ok), UTC stamp, hashed name for a long path (pruned too)" q8
q11() {
    printf '#5\na\n#1\nb\n' > histfile; chmod 600 histfile; printf 'c\n' > notes
    local h; h="$(h256 histfile)"; local ino; ino="$(stat -c %i histfile)"
    tool -p histfile --plain notes
    [[ ${rc} == 1 ]] && unchanged histfile "${h}" && [[ "$(stat -c %i histfile)" == "${ino}" ]] && has "--format zsh or --format bash" || return 1
    [[ -z "$(ls "${HOME}/.local/state/hist-combine" 2>/dev/null)" ]] || return 1
    [[ "${TT}" == "${T}" ]] || return 1
    tool --format zsh -p histfile --plain notes
    [[ ${rc} == 0 ]] && is histfile 'b"#5\na\n#1\nb\nc\n"' || return 1
    printf '%s\n' "[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99" \
        " fc -p; PS1=; HISTSIZE=1000; fc -R '${PWD}/histfile'; fc -ln 1 > '${PWD}/zlist'" > read.zsh
    HISTFILE="${PWD}/unused" zsh -f -i < read.zsh > /dev/null 2>&1
    [[ "$(tr '\n' ' ' < zlist)" == "#5 a #1 b c " ]] || return 1
    printf '#5\na\n#1\nb\n' > bhist; chmod 600 bhist
    tool --format bash -p bhist --plain notes
    [[ ${rc} == 0 ]] && is bhist 'b"c\n#1\nb\n#5\na\n"'
}
repro "R3-1: an unnamed primary is never classified by content (refused, asks for --format); --format zsh merges in order" q11
cd "${W}/au"

# 7: signals. Before the locked step: stops, primary unchanged, no lock/temp, its backup gone.
mk p7.zsh_history 'b": 100:0;a\n"'; h7="$(h256 p7.zsh_history)"
mk s7.zsh_history 'b": 5:0;r\n"'
HIST_COMBINE_PAUSE=after-backup=2 "${T}" -p p7.zsh_history s7.zsh_history > o7 2>&1 & p7=$!
sleep 0.7; kill -TERM "${p7}"; wait "${p7}"; r7=$?
check "7a: SIGTERM before the locked step: exit 1, primary unchanged, no lock, no temp, backup removed" \
    bash -c "[[ ${r7} == 1 ]] && [[ \$(sha256sum p7.zsh_history | cut -c1-64) == ${h7} ]] && [[ ! -e p7.zsh_history.LOCK ]] && ! ls -A | grep -q hist-combine && [[ -z \"\$(ls ${HOME}/.local/state/hist-combine 2>/dev/null)\" ]] && grep -q 'not changed' o7"
HIST_COMBINE_PAUSE=in-lock=2 "${T}" -p p7.zsh_history s7.zsh_history > o7 2>&1 & p7=$!
sleep 0.7; kill -TERM "${p7}"; wait "${p7}"; r7=$?
check "7b: SIGTERM inside the locked step: merge finishes, exit 0, says so truthfully, lock released" \
    bash -c "[[ ${r7} == 0 ]] && grep -q 'r\$' p7.zsh_history && grep -q 'interrupted' o7 && grep -q 'finished first' o7 && [[ ! -e p7.zsh_history.LOCK ]]"
HIST_COMBINE_PAUSE=in-lock=2 "${T}" -p p7.zsh_history s7.zsh_history > /dev/null 2>&1 &
mk p7b.zsh_history 'b": 100:0;a\n"'; mk s7b.zsh_history 'b": 6:0;q\n"'
HIST_COMBINE_PAUSE=in-lock=2 "${T}" -p p7b.zsh_history s7b.zsh_history > o7 2>&1 & p7=$!
sleep 0.7; kill -INT "${p7}"; wait "${p7}"; r7=$?; wait
check "7c: SIGINT inside the locked step is held back the same way" bash -c "[[ ${r7} == 0 ]] && grep -q 'q\$' p7b.zsh_history && grep -q 'interrupted' o7"
mk p7c.zsh_history 'b": 100:0;a\n"'
HIST_COMBINE_FAULT=after-rename "${T}" -p p7c.zsh_history s7.zsh_history > /dev/null 2>&1
check "7d: killed right after the rename: the new file is complete and no lock is left" \
    bash -c "[[ ! -e p7c.zsh_history.LOCK ]] && [[ \"\$(cat p7c.zsh_history)\" == ': 5:0;r'\$'\\n'': 100:0;a' ]]"

# 17: every name along a symlink chain is locked during the final step, none after
mkdir -p chain/d1 chain/d2
mk chain/real.zsh_history 'b": 100:0;a\n"'
ln -s ../real.zsh_history chain/d2/link2; ln -s ../d2/link2 chain/d1/link1
HIST_COMBINE_PAUSE=in-lock=1.5 "${T}" -p chain/d1/link1 s7.zsh_history > /dev/null 2>&1 & pc=$!
sleep 0.8
during="$(ls chain/d1/link1.LOCK chain/d2/link2.LOCK chain/real.zsh_history.LOCK 2>/dev/null | wc -l)"
wait "${pc}"
check "17: PRIMARY.LOCK taken for each link of a symlink chain and the real file (${during}/3), released after" \
    bash -c "[[ ${during} == 3 && ! -e chain/d1/link1.LOCK && ! -e chain/d2/link2.LOCK && ! -e chain/real.zsh_history.LOCK && -L chain/d1/link1 ]] && grep -q r chain/real.zsh_history"

# 3: lock hold time does not depend on the primary's size
genz() { python3 -c '
import sys
n = int(sys.argv[2])
with open(sys.argv[1], "wb") as f:
    for i in range(n): f.write(b": %d:0;cmd-%d with some arguments here\n" % (1600000000 + i, i))' "$1" "$2"; chmod 600 "$1"; }
mk sz.zsh_history 'b": 1700000000:0;new-one\n"'
for mb in 4 40; do
    genz big.zsh_history $(( mb * 1000000 / 42 ))
    out="$(HIST_COMBINE_TIMING=1 "${T}" -p big.zsh_history sz.zsh_history 2>&1)"; rc=$?
    ms="$(sed -n 's/.*lock held \([0-9.]*\) ms.*/\1/p' <<< "${out}")"
    check "3: lock held ${ms} ms for a ${mb} MB primary (< 100 ms)" python3 -c "import sys; sys.exit(0 if ${rc} == 0 and float('${ms:-9999}') < 100 else 1)"
    rm -f big.zsh_history; rm -rf "${HOME}/.local/state/hist-combine"
done

# 3: zsh shells exiting while merges of a 4 MB primary run: their commands must reach the file
genz live.zsh_history 95000
st3="${W}/au/state3"
(
    i=0
    while [[ ! -e stop3 ]]; do
        i=$((i + 1)); printf ': %d:0;bg-merge-%d\n' "$((1700000000 + i))" "${i}" > "bg${i}"
        XDG_STATE_HOME="${st3}" "${T}" -p live.zsh_history "bg${i}" > /dev/null 2>&1 || echo "merge ${i} failed" >> bg.fail
        rm -f "bg${i}"
        echo "${i}" > bg.progress
    done
    echo "${i}" > bg.count
) &
bgp=$!
k=0
while (( k < 8 || $(cat bg.progress 2>/dev/null || echo 0) < 6 )) && (( k < 80 )); do
    k=$((k + 1))
    opts="rcs extended_history append_history"
    (( k % 2 == 0 )) && opts="${opts} inc_append_history"
    printf '%s\n' "[[ \$HOME == ${W}/home && \$HISTFILE == ${W}/* ]] || exit 99" \
        "PS1=; setopt ${opts} no_prompt_cr no_prompt_sp; HISTSIZE=1000 SAVEHIST=1000000" \
        "echo LOSTME-${k} > /dev/null" "sleep 0.$((RANDOM % 9))" > ex.zsh
    HISTFILE="${W}/au/live.zsh_history" zsh -f -i < ex.zsh > /dev/null 2>&1
done
touch stop3; wait "${bgp}"
nbg="$(cat bg.count)"
check "3: ${k} zsh shells exiting during ${nbg} merges of a 4 MB primary: every last command on disk, every merge in" python3 - "${nbg}" "${k}" <<'EOF'
import re, sys, os
d = open("live.zsh_history", "rb").read().decode()
n = int(sys.argv[1])
ok = n >= 6 and all(f"echo LOSTME-{k} > /dev/null" in d for k in range(1, int(sys.argv[2]) + 1))
merged = set(re.findall(r"bg-merge-(\d+)\n", d))
ok = ok and not os.path.exists("bg.fail") and all(str(i) in merged for i in range(1, n + 1))
sys.exit(0 if ok else 1)
EOF
rm -rf live.zsh_history "${st3}"

# kill -9 at random moments: the primary is always the old or the new file; count left locks
genz k.zsh_history 25000
cp k.zsh_history k.orig
locks=0; temps=0; bad=0; runs=40
for i in $(seq 1 "${runs}"); do
    printf ': %d:0;kill-%d\n' "$((1700000000 + i))" "${i}" > ks
    cp k.zsh_history k.before
    "${T}" -p k.zsh_history ks > /dev/null 2>&1 & kp=$!
    sleep "0.$(printf '%03d' $((RANDOM % 400)))"
    kill -9 "${kp}" 2>/dev/null; wait "${kp}" 2>/dev/null
    [[ -e k.zsh_history.LOCK ]] && locks=$((locks + 1))
    ls -A | grep -q 'hist-combine-.*\.tmp' && temps=$((temps + 1))
    rm -f k.zsh_history.LOCK .k.zsh_history.hist-combine-*.tmp
    cat k.before ks > k.want 2>/dev/null
    python3 - <<'EOF' || bad=$((bad + 1))
import sys
d = open("k.zsh_history", "rb").read()
b = open("k.before", "rb").read()
new = open("ks", "rb").read()
sys.exit(0 if d == b or (len(d) == len(b) + len(new) and sorted(d.splitlines()) == sorted((b + new).splitlines())) else 1)
EOF
    rm -rf "${HOME}/.local/state/hist-combine"
done
echo "      kill -9 at random times in ${runs} merges (1 MB primary): lock left ${locks} times, temp file left ${temps} times"
check "kill -9 at random moments: primary always exactly the old or the complete new file (${bad} bad)" bash -c "[[ ${bad} == 0 ]]"
rm -f k.* ks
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

check "nothing was added to or removed from the real backup directories (${REAL_STATES[*]})" \
    bash -c '[[ "$1" == "$2" ]]' _ "${REAL_STATE_LIST}" "$(real_states)"

echo
echo "${npass} passed, ${nfail} failed"
(( nfail == 0 ))
