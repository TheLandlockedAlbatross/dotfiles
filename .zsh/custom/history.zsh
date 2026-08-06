####################################################################################################
# History
# Mostly based on tips from https://www.soberkoder.com/unlimited-bash-history/
#
# Env vars (per-shell override wins over the global one):
#   HISTORY_MODE / HISTORY_MODE_ZSH = agnostic (default) | shell
#       agnostic: `h` reports a merged, time-ordered, shell-tagged view across zsh/bash/fish
#                 via ~/.config/shell/hist-merge (read-only; no history files are modified)
#       shell:    `h` reports only zsh's own history
#   HISTORY_SCOPE / HISTORY_SCOPE_ZSH = local (default) | global
#       local:  use ./.zsh_history if it exists and cwd != HOME, else ~/.zsh_history
#       global: always ~/.zsh_history
####################################################################################################

# Shared HISTFILE settings, applied at startup and by hh when switching HISTFILE
_hist_apply_settings() {
    HISTSIZE=10000000
    SAVEHIST=10000000
    setopt BANG_HIST                 # Treat the '!' character specially during expansion.
    setopt EXTENDED_HISTORY          # Write the history file in the ":start:elapsed;command" format.
    setopt INC_APPEND_HISTORY        # Write to the history file immediately, not when the shell exits.
    setopt SHARE_HISTORY             # Share history between all sessions.
    setopt HIST_EXPIRE_DUPS_FIRST    # Expire duplicate entries first when trimming history.
    setopt HIST_IGNORE_DUPS          # Don't record an entry that was just recorded again.
    setopt HIST_IGNORE_ALL_DUPS      # Delete old recorded entry if new entry is a duplicate.
    setopt HIST_FIND_NO_DUPS         # Do not display a line previously found.
    setopt HIST_IGNORE_SPACE         # Don't record an entry starting with a space.
    setopt HIST_SAVE_NO_DUPS         # Don't write duplicate entries in the history file.
    setopt HIST_REDUCE_BLANKS        # Remove superfluous blanks before recording entry.
    setopt HIST_VERIFY               # Don't execute immediately upon history expansion.
    setopt HIST_BEEP                 # Beep when accessing nonexistent history.
    setopt APPEND_HISTORY
}

# If custom ~/.zsh_history in current folder respect it (unless scoped global)
if [[ "${HISTORY_SCOPE_ZSH:-${HISTORY_SCOPE:-local}}" == "local" && -f "$(pwd)/.zsh_history" && "$(pwd)" != "${HOME}" ]]; then
    HISTFILE="$(pwd)/.zsh_history"
else
    HISTFILE="$HOME/.zsh_history"
fi
_hist_apply_settings

# fc aliases
h_func() {
    usage() {
            cat <<EOF
h: various fc aliases for convenience
USAGE:
    h
    h [text]
    h [number]
    h [number] .
    h [number] b
    h -h | --help

Options:
If passed nothing, print HISTFILE
If passed text, search for it in HISTFILE for with ripgrep
If passed number, print out that line # of HISTFILE
If passed number + '.', run command at that line number of HISTFILE
If passed number + 'b', run command at that line number of HISTFILE in background
if passed -h, --help, show this help message

Mode (HISTORY_MODE_ZSH, then HISTORY_MODE; default agnostic):
agnostic = read-only merged view across zsh/bash/fish via hist-merge; shell = zsh only
EOF
    }
    local mode="${HISTORY_MODE_ZSH:-${HISTORY_MODE:-agnostic}}"
    local merge="${HOME}/.config/shell/hist-merge"
    [[ -x "${merge}" ]] || mode="shell"
    if [[ -n "${1}" ]]; then
        if [[ "${1}" == <-> ]]; then
            local res
            if [[ "${mode}" == "agnostic" ]]; then
                res=$("${merge}" --raw "${1}")
            else
                res=$(fc -ln "${1}" "${1}")
            fi
            if [[ "${2}" == '.' ]]; then
                eval "${res}"
            elif [[ "${2}" == 'b' ]]; then
                eval "${res} &"
            elif [[ -z "${2}" ]]; then
                echo "${res}"
            else
                usage
            fi
        elif [[ "${1}" == '--help' || "${1}" == '-h' ]]; then
            usage
        else
            if [[ "${mode}" == "agnostic" ]]; then
                "${merge}" | rg "${1}"
            else
                fc -lf 1 | rg "${1}"
            fi
        fi
    else
        if [[ "${mode}" == "agnostic" ]]; then
            "${merge}"
        else
            fc -lf 1
        fi
    fi
}
alias h='h_func '

# quick way to start custom zsh history that has all of current history to start
hh_func() {
    usage() {
        cat <<EOF
Replace current HISTFILE with one in current directory $(pwd)
Usage: $0 [-y|-h]

Options:
-y, --yes\t\tAutomatically continue without prompting
-h, --help\t\tShow this help message and exit
EOF
    }

    # Default: do not auto-confirm
    local auto_confirm=false

    # Parse arguments
    if [[ $# -gt 1 ]]; then
        usage
        return 1
    fi
    if [[ $# -eq 1 ]]; then
        case "$1" in
            -y|--yes)
                auto_confirm=true
                ;;
            -h|--help)
                usage
                return 0
                ;;
            *)
                usage
                return 1
                ;;
        esac
    fi

    if ! ${auto_confirm}; then
        echo -n "Do you want to replace current HISTFILE with one in current directory? [y/N]: "
        read -r answer
        case "$answer" in
            [yY][eE][sS]|[yY]) ;;
            *)
                echo "Aborted."
                return 1
                ;;
        esac
    fi

    local OLD_HISTFILE="${HISTFILE}"
    HISTFILE="$(pwd)/.zsh_history"
    if [[ ! -f "${HISTFILE}" && "$(pwd)" != "${HOME}" ]]; then
        cat "${OLD_HISTFILE}" > "${HISTFILE}"
    fi
    _hist_apply_settings
    echo "Switched HISTFILE to ${HISTFILE} from ${OLD_HISTFILE}"
}
alias hh='hh_func '

# History search bindings
autoload -U up-line-or-beginning-search
autoload -U down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
# bindkey "^[[1;5A" up-line-or-beginning-search # Ctrl+Up
# bindkey "^[[1;5B" down-line-or-beginning-search # Ctrl+Down
