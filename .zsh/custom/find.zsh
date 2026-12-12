####################################################################################################
# find family
####################################################################################################

# fix inconsistent naming of fd/fdfind
if [[ -n $(command -v fdfind) ]]; then
    alias fd='fdfind'
elif [[ -n $(command -v fd) ]]; then
    alias fdfind='fd'
fi

# findchain: a find variant over numbered folders (1, 1.2, 2.10.3, ...). Three directions:
#   up (default)  from a file, climb the numbered folders above it to the first non-numbered one
#   down (-d)     from a file or folder, descend through numbered subfolders until the numbers stop
#   level (-l)    every numbered folder at a level (3 -> 3, 3.1, 3.111; 3.1 -> 3.1, 3.11, ...)
# Each folder gives N files (-n) of one extension (-e), or by a rule (-x asc|desc|all, -X file).
# -L N stops after N levels of travel from the start: N folders up (up, -l -u) or N levels of
# numbered subfolders down (-d). The start is level 0; a level counts even if it gives no files.
_findchain_help() {
    cat <<'EOF'
findchain - collect files through numbered folders (1, 1.2, 2.10.3, ...)

usage: findchain    [ext opts] [-n N] [-L N] [-k] [-r] [-s sep | -0] [--] <file>
       findchain -d [ext opts] [-n N] [-L N] [-k] [-r] [-s sep | -0] [--] [file | folder]
       findchain -l LEVEL [-u [-L N] [-k]] [ext opts] [-n N] [-r] [-s sep | -0] [--] [folder ...]
ext opts: -e ext | -x asc | -x desc | -x all | -X orderfile

UP (default). Start at <file>, which sits in numbered folders like
Top/1.2/2.3/3.1/file.md. Take files from the file's folder, then its
parent, and so on up, while the folder names are numbers. Stop at the
first folder whose name is not a number (Top above); its files are not
included. Prints top-down, the starting file last.

DOWN (-d). Start at a file or a folder (default: the current folder).
Take files from the start, then from every numbered subfolder below it,
going deeper while the folder names are numbers; a branch ends at a
folder whose name is not a number. Prints in tree order, the starting
file first: a folder, then its subfolders, then its next sibling.
A starting folder whose name is not a number gives no files itself.

LEVEL (-l LEVEL). Search each folder given (default: the current one)
and everything below it for numbered folders at LEVEL. LEVEL 3 means 3
and anything after a decimal point (3.1, 3.2, 3.111, not 30); 3.1 means
3.1 and longer decimals (3.11, 3.12, 3.111, not 3.2). Tree order.

Which files a folder gives:
  -e ext   only this extension (default: the starting file's own; with
           no starting file, any file)
  -x asc   one extension per folder: of the extensions it has, the first
           alphabetically (md before txt)
  -x desc  one extension per folder: the last alphabetically
  -X FILE  one extension per folder: the first one present from the list
           in FILE (one extension per line, # comments, dots optional)
  -x all   every extension in the folder, N files of each
           With a starting file, its own folder gives only the starting
           file's extension under any -x/-X; the rules apply from the
           next folder on (on 5.x: 5.x's own extension, then all of 6).
           -x and -X skip files that have no extension.
  -n N     files per folder (per extension with -x all); default 1. The
           starting file counts as one of its folder's N.

Other options:
  -L N     go at most N levels from the start (default: no limit). The
           start is level 0, so -L 0 gives the start alone.
           up: the file's folder plus at most N numbered folders above it
           down: the start plus at most N levels of numbered subfolders
           (-L 1: its direct numbered subfolders, and no deeper)
           -l -u: at most N numbered folders above each match
           A level counts whether or not its folder gives files, so -k
           does not reach further. Not accepted with -l without -u,
           where nothing is travelled.
  -k       don't stop at a numbered folder that gives no files: keep
           climbing (up, -l -u) or keep descending that branch (down)
  -u       with -l: also take from the numbered folders above each match,
           climbing until the first non-numbered folder; a folder shared
           by several matches prints once
  -r       reverse the printed order
  -s sep   separator between paths (default: a space); escapes work:
           -s '\n' one per line, -s '\t' tabs, -s ', ' commas
  -0       end every path with a NUL byte, for xargs -0 / read -d ''
           (use this when names may have spaces or newlines)
  -h       this help (also --help, -help, -?, help, --usage)
  --       end of options, for a file name that starts with -

Paths print absolute. Within a folder files sort byte-wise (a.txt before
a2.txt), folders by their numbers as text (3, 3.1, 3.11, 3.2).

examples:
  findchain Top/1.2/2.3/3.1/x.md          Top/1.2/a.md Top/1.2/2.3/b.md .../x.md
  findchain -n 2 -s '\n' x.md             two per folder, one path per line
  findchain -k -e txt x.md                .txt files, skip folders with none
  findchain -0 x.md | xargs -0 cat        safe with any file names
  findchain -L 1 Top/1.2/2.3/3.1/x.md     only 2.3/b.md and 3.1/x.md
  findchain -d Top/5                      5, 5.1, 5.1.1, 5.2, ... (any file)
  findchain -d -L 1 Top/5                 5 and its direct subfolders 5/1, 5/2, ...
  findchain -d -x all 5.2/x.md            x.md, then every extension below
  findchain -d -X order.txt Top           per folder, the first of order.txt's
  findchain -l 3 -e txt                   1/2/3/b.txt 1/2/3.1/a.txt ... below .
  findchain -l 3 -u -x asc Notes          level 3 under Notes plus the folders above
EOF
}

# Files one folder gives under the current rules, into $reply. Reads findchain's locals
# (ext policy order max) through zsh's dynamic scope. With $2, the starting file (absolute):
# only its extension, the file itself left out (the caller places it), so N-1 more.
_findchain_pick() {
    local d=$1 start=$2 e f
    local -a files exts
    reply=()
    if [[ -n $start ]]; then
        e=${ext:-${start:t:e}}
        [[ -n $e ]] && files=($d/*.$e(N-.))
        files=(${files:#$start})
        reply=(${files[1,max-1]})
        return
    fi
    if [[ -n $ext ]]; then
        files=($d/*.$ext(N-.))
        reply=(${files[1,max]})
        return
    fi
    files=($d/*(N-.))
    if [[ -z $policy ]]; then
        reply=(${files[1,max]})
        return
    fi
    for f in $files; do exts+=(${f:t:e}); done
    exts=(${(ou)exts})
    case $policy in
        all)
            for e in $exts; do reply+=(${${(M)files:#*.$e}[1,max]}); done
            return ;;
        asc)  e=$exts[1] ;;
        desc) e=$exts[-1] ;;
        order)
            e=
            for f in $order; do
                (( ${exts[(Ie)$f]} )) && { e=$f; break }
            done ;;
    esac
    [[ -n $e ]] && reply=(${${(M)files:#*.$e}[1,max]})
}

# Down mode: every numbered subfolder of $1 in tree order, appended to findchain's $out.
# $2 is the level of those subfolders below the start (1 for the first call), checked against -L.
_findchain_down() {
    local c
    (( $#o_L && $2 > lim )) && return
    for c in $1/*(N/); do
        [[ ${c:t} =~ $re ]] || continue
        _findchain_pick $c
        (( $#reply || $#o_k )) || continue
        out+=($reply)
        _findchain_down $c $(( $2 + 1 ))
    done
}

# An error line plus the pointer to --help ($hint is findchain's local)
_findchain_err() { print -ru2 -- "findchain: $*"; print -u2 $hint }

findchain() {
    emulate -L zsh
    local LC_COLLATE=C
    local a
    for a in "$@"; do
        [[ $a == -- ]] && break
        case $a in
            -h|-H|-\?|--help|-help|--h|--usage|-usage|--info|-info|--man)
                _findchain_help; return 0 ;;
            help|usage|\?|wtf)
                [[ -e $a ]] || { _findchain_help; return 0 } ;;
        esac
    done
    if (( ! $# )); then _findchain_help; return 0; fi

    local hint="findchain: run 'findchain --help' for how to use it"
    local -a o_e o_n o_k o_r o_s o_0 o_l o_u o_d o_x o_X o_L
    zparseopts -D -F -K -- e:=o_e n:=o_n k=o_k r=o_r s:=o_s 0=o_0 l:=o_l u=o_u d=o_d x:=o_x X:=o_X L:=o_L \
        || { print -u2 $hint; return 2 }

    local ext=${o_e[-1]#.} max=${o_n[-1]:-1} policy= re='^[0-9]+(\.[0-9]+)*$'
    local lim=${o_L[-1]} up=0
    local -a order reply out

    # Checks shared by every mode
    [[ $ext != */* ]] || { _findchain_err "-e takes just an extension like md, without /"; return 2 }
    [[ $max == <1-> ]] || { _findchain_err "-n wants a whole number of 1 or more (got ${(q+)max})"; return 2 }
    (( ! $#o_L )) || [[ $lim == <0-> ]] || { _findchain_err "-L wants a whole number of 0 or more (got ${(q+)lim})"; return 2 }
    (( $#o_L && $#o_l && ! $#o_u )) && { _findchain_err "in level mode -L only applies with -u (it limits the climb above the matches)"; return 2 }
    (( $#o_s && $#o_0 )) && { _findchain_err "-s and -0 both set the separator; pick one"; return 2 }
    (( $#o_e && ($#o_x || $#o_X) )) && { _findchain_err "-e names one extension; -x/-X choose per folder; use one of them"; return 2 }
    (( $#o_x && $#o_X )) && { _findchain_err "-x and -X both choose the extension; pick one"; return 2 }
    (( $#o_d && $#o_l )) && { _findchain_err "-d (down from a start) and -l (a level) are separate modes; pick one"; return 2 }
    (( $#o_u && ! $#o_l )) && { _findchain_err "-u goes with -l (up mode already climbs; -d goes down)"; return 2 }
    if (( $#o_x )); then
        policy=${o_x[-1]}
        [[ $policy == (asc|desc|all) ]] || { _findchain_err "-x wants asc, desc or all (got ${(q+)policy}); a custom order goes in a file with -X"; return 2 }
    elif (( $#o_X )); then
        local of=${o_X[-1]} line
        [[ -f $of && -r $of ]] || { _findchain_err "-X: can't read ${(q+)of}"; return 1 }
        for line in "${(@f)$(<$of)}"; do
            line=${${line%%\#*}//[[:space:]]/}
            line=${line#.}
            [[ -n $line ]] && order+=($line)
        done
        (( $#order )) || { _findchain_err "-X: ${(q+)of} lists no extensions"; return 2 }
        policy=order
    fi

    local sep=' ' nul=0
    if (( $#o_0 )); then
        nul=1
    elif (( $#o_s )); then
        sep=${(g::)o_s[-1]}
        [[ $sep == $'\0' ]] && nul=1
    fi

    # :a = absolute without resolving symlinks, so a linked file keeps its own folder.
    # Names stay plain data throughout: globs never re-split, and $ext/$e/$d are matched
    # literally (no GLOB_SUBST).
    local d f p r
    if (( $#o_l )); then
        # LEVEL
        local lvl=${o_l[-1]} n k
        [[ $lvl =~ $re ]] || { _findchain_err "-l wants a numbered level like 3 or 3.1 (got ${(q+)lvl})"; return 2 }
        (( $#o_k && ! $#o_u )) && { _findchain_err "in level mode -k only applies with -u (climbing above the matches)"; return 2 }
        local -a roots=("$@") keys
        (( $#roots )) || roots=(.)
        local -A bykey
        for r in $roots; do
            [[ -d $r ]] || { print -ru2 -- "findchain: not a folder: ${(q+)r}"; return 1 }
            for d in ${r:a} ${r:a}/**/*(N/); do
                n=${d:t}
                [[ $n =~ $re ]] || continue
                # 3 takes 3 and 3.<anything>; 3.1 takes 3.1<anything> (3.11, 3.1.2, ...)
                if [[ $lvl == *.* ]]; then
                    [[ $n == $lvl* ]] || continue
                else
                    [[ $n == $lvl || $n == $lvl.* ]] || continue
                fi
                # Key with / as the lowest byte: a folder sorts before its own subfolders,
                # and those before the next sibling (3, 3/x, 3.1, 3.11, 3.2).
                bykey[${d//\//$'\1'}]=$d
                if (( $#o_u )); then
                    p=${d:h} up=0
                    while [[ ${p:t} =~ $re ]] && (( ! $#o_L || up < lim )); do
                        if [[ -n ${bykey[${p//\//$'\1'}]} ]]; then
                            # Already climbed from here. Under -L that climb may have run out
                            # of levels sooner than this one will, so carry on above it.
                            (( $#o_L )) || break
                        else
                            _findchain_pick $p
                            (( $#reply || $#o_k )) || break
                            bykey[${p//\//$'\1'}]=$p
                        fi
                        p=${p:h}
                        (( ++up ))
                    done
                fi
            done
        done
        keys=(${(ok)bykey})
        for k in $keys; do
            _findchain_pick $bykey[$k]
            out+=($reply)
        done
    elif (( $#o_d )); then
        # DOWN
        (( $# <= 1 )) || { _findchain_err "-d takes one start, a file or a folder (got $#)"; return 2 }
        f=${1:-.}
        if [[ -f $f ]]; then
            [[ -n $ext || -n $policy || -n ${f:t:e} ]] || { _findchain_err "${f:t} has no extension; say which with -e (e.g. -e md)"; return 2 }
            [[ -z $ext && -z $policy ]] && ext=${f:t:e}
            d=${f:a:h}
            _findchain_pick $d ${f:a}
            out=(${f:a} $reply)
            [[ ${d:t} =~ $re ]] && _findchain_down $d 1
        elif [[ -d $f ]]; then
            d=${f:a}
            if [[ ${d:t} =~ $re ]]; then
                _findchain_pick $d
                if (( $#reply || $#o_k )); then
                    out=($reply)
                    _findchain_down $d 1
                fi
            else
                _findchain_down $d 1
            fi
        else
            print -ru2 -- "findchain: no such file or folder: ${(q+)f}"; return 1
        fi
    else
        # UP
        if (( $# != 1 )); then
            (( $# )) && print -ru2 -- "findchain: give exactly one starting file (got $#: ${(j: :)${(q+)@}})" \
                     || print -u2 "findchain: no starting file given"
            print -u2 $hint; return 2
        fi
        f=$1
        if [[ ! -f $f ]]; then
            [[ -d $f ]] && print -ru2 -- "findchain: ${(q+)f} is a folder; give a file inside the numbered folders (or -d to go down from a folder)" \
                        || print -ru2 -- "findchain: no such file: ${(q+)f}"
            print -u2 $hint; return 1
        fi
        [[ -n $ext || -n $policy || -n ${f:t:e} ]] || { _findchain_err "${f:t} has no extension; say which with -e (e.g. -e md)"; return 2 }
        # Without -e or a rule, every folder uses the starting file's extension
        [[ -z $ext && -z $policy ]] && ext=${f:t:e}
        d=${f:a:h}
        out=(${f:a})
        if [[ ${d:t} =~ $re ]]; then
            _findchain_pick $d ${f:a}
            out=($reply $out)
            d=${d:h}
            while [[ ${d:t} =~ $re ]] && (( ! $#o_L || up < lim )); do
                _findchain_pick $d
                (( $#reply || $#o_k )) || break
                out=($reply $out)
                d=${d:h}
                (( ++up ))
            done
        fi
    fi

    (( $#o_r )) && out=(${(Oa)out})
    (( $#out )) || return 1
    if (( nul )); then
        print -rN -- $out
    else
        print -r -- ${(pj:$sep:)out}
    fi
}
