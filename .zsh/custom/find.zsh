####################################################################################################
# find family
####################################################################################################

# fix inconsistent naming of fd/fdfind
if [[ -n $(command -v fdfind) ]]; then
    alias fd='fdfind'
elif [[ -n $(command -v fd) ]]; then
    alias fdfind='fd'
fi

# findchain: a find variant. From a file in Top/1.2/2.3/.../file.ext, walk up through the numbered
# folders (1, 1.2, 2.10.3, ...) collecting files of one extension, stop at the first
# non-numbered folder, and print the list top-down (the starting file last; -r flips it).
_findchain_help() {
    cat <<'EOF'
findchain - find files of one extension up a chain of numbered folders (1, 1.2, 2.10.3, ...)

usage: findchain [-e ext] [-n N] [-k] [-r] [-s sep | -0] [--] <file>

Start at <file>, which sits in numbered folders like Top/1.2/2.3/3.1/file.md.
Take files with the same extension from the file's folder, then its parent,
and so on up, while the folder names are numbers (1, 1.2, 2.10.3, ...).
Stop at the first folder whose name is not a number (Top above); its files
are not included. Print the list from the top down, the starting file last.

  -e ext   extension to collect (default: the starting file's own)
  -n N     files to take from each folder (default 1; the starting file
           counts as one of its folder's N)
  -k       keep climbing past a numbered folder with no matching file
           (default: stop there)
  -r       reverse: starting file first, then climbing up
  -s sep   separator between paths (default: a space); escapes work:
           -s '\n' one per line, -s '\t' tabs, -s ', ' commas
  -0       end every path with a NUL byte, for xargs -0 / read -d ''
           (use this when names may have spaces or newlines)
  -h       this help (also --help, -help, -?, help, --usage)
  --       end of options, for a file name that starts with -

examples:
  findchain Top/1.2/2.3/3.1/x.md          Top/1.2/a.md Top/1.2/2.3/b.md .../x.md
  findchain -n 2 -s '\n' x.md             two per folder, one path per line
  findchain -k -e txt x.md                .txt files, skip folders with none
  findchain -0 x.md | xargs -0 cat        safe with any file names
EOF
}

findchain() {
    emulate -L zsh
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
    local -a o_e o_n o_k o_r o_s o_0
    zparseopts -D -F -K -- e:=o_e n:=o_n k=o_k r=o_r s:=o_s 0=o_0 || { print -u2 $hint; return 2 }
    if (( $# != 1 )); then
        (( $# )) && print -ru2 -- "findchain: give exactly one starting file (got $#: ${(j: :)${(q+)@}})" \
                 || print -u2 "findchain: no starting file given"
        print -u2 $hint; return 2
    fi

    local f=$1
    if [[ ! -f $f ]]; then
        [[ -d $f ]] && print -ru2 -- "findchain: ${(q+)f} is a folder; give a file inside the numbered folders" \
                    || print -ru2 -- "findchain: no such file: ${(q+)f}"
        print -u2 $hint; return 1
    fi
    local ext=${${o_e[-1]:-${f:e}}#.} max=${o_n[-1]:-1}
    [[ -n $ext ]] || { print -u2 "findchain: ${f:t} has no extension; say which with -e (e.g. -e md)"; return 2 }
    [[ $ext != */* ]] || { print -u2 "findchain: -e takes just an extension like md, without /"; return 2 }
    [[ $max == <1-> ]] || { print -ru2 -- "findchain: -n wants a whole number of 1 or more (got ${(q+)max})"; return 2 }
    (( $#o_s && $#o_0 )) && { print -u2 "findchain: -s and -0 both set the separator; pick one"; return 2 }

    local sep=' ' nul=0
    if (( $#o_0 )); then
        nul=1
    elif (( $#o_s )); then
        sep=${(g::)o_s[-1]}
        [[ $sep == $'\0' ]] && nul=1
    fi

    # :a = absolute without resolving symlinks, so a linked file keeps its own folder.
    # Names stay plain data throughout: globs never re-split, $ext/$d are matched
    # literally (no GLOB_SUBST), including inside the ${chunk:#$abs} exclusion.
    local abs=${f:a} d=${f:a:h} re='^[0-9]+(\.[0-9]+)*$'
    local -a out=($abs) chunk

    # Starting folder: the file itself counts as one of its N
    if [[ ${d:t} =~ $re ]]; then
        chunk=($d/*.$ext(N-.))
        chunk=(${chunk:#$abs})
        out=(${chunk[1,max-1]} $out)
        d=${d:h}
        while [[ ${d:t} =~ $re ]]; do
            chunk=($d/*.$ext(N-.))
            (( $#chunk || $#o_k )) || break
            out=(${chunk[1,max]} $out)
            d=${d:h}
        done
    fi
    (( $#o_r )) && out=(${(Oa)out})

    if (( nul )); then
        print -rN -- $out
    else
        print -r -- ${(pj:$sep:)out}
    fi
}
