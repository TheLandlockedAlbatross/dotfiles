#!/bin/zsh
# zsh-only: if bash sources this by mistake, stop before the zsh syntax below and say how to switch
[ -n "$ZSH_VERSION" ] || { echo "~/.zshrc is zsh-only; to switch run: exec zsh" >&2; return 0 2>/dev/null || exit 0; }

####################################################################################################
# Preliminary
####################################################################################################
# If not running interactively, don't do anything
[[ "$-" != *i* ]] && return

# Read the saved prompt choice early so p10k's instant prompt can run before anything prints
# (choice is made/changed via prompt-pick, defined in the Prompt section below)
ZSH_PROMPT_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/zsh/prompt"
[[ -r "$ZSH_PROMPT_FILE" ]] && ZSH_PROMPT=$(<"$ZSH_PROMPT_FILE") || ZSH_PROMPT=""
if [[ "$ZSH_PROMPT" == p10k && -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
    source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

export ZSH="${HOME}/.zsh"
mkdir -p "${ZSH}"

####################################################################################################
# Prompt
####################################################################################################
# Asks once (none | p10k | starship, the latter only when installed), remembers the answer in
# $ZSH_PROMPT_FILE; run prompt-pick anytime to change it
prompt-pick() {
    local -a options=(none p10k)
    (( $+commands[starship] )) && options+=(starship)
    local choice
    local PS3="Prompt? "
    select choice in $options; do
        [[ -n "$choice" ]] && break
    done
    mkdir -p "${ZSH_PROMPT_FILE:h}"
    print -r -- "$choice" >| "$ZSH_PROMPT_FILE"
    ZSH_PROMPT="$choice"
    print "Prompt set to '${choice}' — run 'exec zsh' to apply."
}

# No saved choice: use the omarchy prompt (starship + ~/.config/starship.toml) without asking
if [[ -z "$ZSH_PROMPT" ]]; then
    (( $+commands[starship] )) && ZSH_PROMPT=starship || ZSH_PROMPT=none
fi

case "$ZSH_PROMPT" in
    p10k)
        if [[ ! -d ${ZSH}/themes/powerlevel10k ]]; then
            git clone --depth 1 -- https://github.com/romkatv/powerlevel10k.git "${ZSH}/themes/powerlevel10k/"
        fi
        source "${ZSH}/themes/powerlevel10k/powerlevel10k.zsh-theme"
        # To customize, run `p10k configure` or edit ~/.p10k.zsh
        [[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh
        ;;
    starship)
        (( $+commands[starship] )) && eval "$(starship init zsh)"
        ;;
esac

####################################################################################################
# Plugins
####################################################################################################
mkdir -p "${ZSH}/plugins"
# znap
if [[ ! -f ${ZSH}/plugins/marlonrichert/znap/znap.zsh ]]; then
    git clone --depth 1 -- https://github.com/marlonrichert/zsh-snap.git "${ZSH}/plugins/marlonrichert/znap"
fi
zstyle ':znap:*' repos-dir "${ZSH}/plugins"
source "${ZSH}/plugins/marlonrichert/znap/znap.zsh"

#znap source marlonrichert/zsh-autocomplete

if [[ ! -d ${ZSH}/plugins/zsh-users/zsh-autosuggestions/ ]]; then
    git clone --depth 1 -- https://github.com/zsh-users/zsh-autosuggestions/ "${ZSH}/plugins/zsh-users/zsh-autosuggestions"
fi
znap source zsh-users/zsh-autosuggestions

if [[ ! -d ${ZSH}/plugins/zsh-users/zsh-syntax-highlighting/ ]]; then
    git clone --depth 1 -- https://github.com/zsh-users/zsh-syntax-highlighting/ "${ZSH}/plugins/zsh-users/zsh-syntax-highlighting"
fi
znap source zsh-users/zsh-syntax-highlighting

# if [[ ! -f ${ZSH}/plugins/zsh-users/zsh-autosuggestions/zsh-history-substring-search.zsh ]]; then
#     git clone --depth 1 -- https://github.com/zsh-users/zsh-history-substring-search/ "${ZSH}/plugins/zsh-users/zsh-history-substring-search"
# fi
# znap source zsh-users/zsh-history-substring-search

if [[ ! -d ${ZSH}/plugins/MichaelAquilina/zsh-you-should-use/ ]]; then
    git clone --depth 1 -- https://github.com/MichaelAquilina/zsh-you-should-use/ "${ZSH}/plugins/MichaelAquilina/zsh-you-should-use"
fi
znap source MichaelAquilina/zsh-you-should-use

if [[ ! -d ${ZSH}/plugins/agkozak/zsh-z/ ]]; then
    git clone --depth 1 -- https://github.com/agkozak/zsh-z "${ZSH}/plugins/agkozak/zsh-z"
fi
znap source agkozak/zsh-z

####################################################################################################
# Keybindings
####################################################################################################
# Word-wise editing (alacritty CSI sequences). WORDCHARS without '/' so
# word ops stop at path components instead of eating whole paths.
WORDCHARS="${WORDCHARS//\//}"
bindkey '^[[3~' delete-char           # Delete
bindkey '^[[3;5~' kill-word           # Ctrl+Delete
bindkey '^H' backward-kill-word       # Ctrl+Backspace
bindkey '^[[1;5C' forward-word        # Ctrl+Right
bindkey '^[[1;5D' backward-word       # Ctrl+Left

####################################################################################################
# Custom
####################################################################################################
export ZSH_CUSTOM="${ZSH}/custom"
mkdir -p "${ZSH_CUSTOM}"

# Omarchy's interactive layer: envs, aliases, and functions are zsh-compatible, so source the
# live files (their updates flow through); shell/init stay bash-only (bash-completion, bind,
# bash-specific inits). Sourced before the custom files below so those can override.
if [[ -d ~/.local/share/omarchy/default/bash ]]; then
    source ~/.local/share/omarchy/default/bash/envs
    # On a re-source (r, source ~/.zshrc) an earlier alias of the same name (n, open, ...)
    # would expand inside `name() {` and break the parse, so drop those aliases first.
    () {
        local -a fns=(${(f)"$(grep -hoE '^[A-Za-z0-9_-]+\(\)' ~/.local/share/omarchy/default/bash/{aliases,functions} 2>/dev/null)"})
        (( $#fns )) && unalias ${fns%\(\)} 2>/dev/null
        return 0
    }
    source ~/.local/share/omarchy/default/bash/aliases
    source ~/.local/share/omarchy/default/bash/functions
fi

# Get my custom aliases etc
#source <(cat "${ZSH}/custom/"*.zsh)
for config_file ($ZSH_CUSTOM/*.zsh(N)); do
    source "$config_file"
done

# Machine-local overrides, never committed (.zsh/ allowlist covers only custom/)
[[ -f "${ZSH}/local.zsh" ]] && source "${ZSH}/local.zsh"

# X11-only scripts and env vars (skipped on Wayland/headless sessions)
if [[ -z "${WAYLAND_DISPLAY}" && "${XDG_SESSION_TYPE}" != "wayland" && -n "${DISPLAY}" ]]; then
    for config_file ($ZSH_CUSTOM/x11/*.zsh(N)); do
        source "$config_file"
    done
fi

# Speed up completion
autoload -Uz compinit && compinit -C

# Quick config editing
alias ze="${EDITOR} ~/.zshrc ${ZSH}"

####################################################################################################
# 3rd party scripts
####################################################################################################
# Cargo
if [[ -f "$HOME/.cargo/env" ]]; then
    source "$HOME/.cargo/env"
fi

# Go
if [[ -d /usr/local/go ]]; then
    # Set GOROOT
    export GOROOT=/usr/local/go
    # Set GOPATH
    export GOPATH=$HOME/go
    # Add Go binaries to the system path
    export PATH=$GOPATH/bin:$GOROOT/bin:$PATH
fi

# nvm
export NVM_DIR="$([ -z "${XDG_CONFIG_HOME-}" ] && printf %s "${HOME}/.nvm" || printf %s "${XDG_CONFIG_HOME}/nvm")"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh" # This loads nvm

if [[ -x /home/linuxbrew/.linuxbrew/bin/brew ]]; then
    # Remove Homebrew from PATH if present
    export PATH=$(echo "$PATH" | tr ':' '\n' | grep -v 'linuxbrew' | tr '\n' ':' | sed 's/:$//')

    # Load Homebrew environment variables, but don't prepend to PATH
    eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv | grep -v '^export PATH=')"

    # Append Homebrew's bin directories to the end of PATH
    export PATH="$PATH:/home/linuxbrew/.linuxbrew/bin:/home/linuxbrew/.linuxbrew/sbin"
fi

#THIS MUST BE AT THE END OF THE FILE FOR SDKMAN TO WORK!!!
export SDKMAN_DIR="$HOME/.sdkman"
[[ -s "$HOME/.sdkman/bin/sdkman-init.sh" ]] && source "$HOME/.sdkman/bin/sdkman-init.sh"

export PYENV_ROOT="$HOME/.pyenv"
[[ -d $PYENV_ROOT/bin ]] && export PATH="$PYENV_ROOT/bin:$PATH"
if command -v pyenv &> /dev/null; then
    eval "$(pyenv init - zsh)"
    if pyenv commands | grep -q virtualenv-init; then
        eval "$(pyenv virtualenv-init -)"
    fi
fi
#eval "$(HISTFILE=${HISTFILE} atuin init zsh --disable-up-arrow)"


# uv
[[ -f "$HOME/.local/bin/env" ]] && . "$HOME/.local/bin/env"

# Android
[[ -d /opt/android-studio-for-platform/bin ]] && export PATH="$PATH:/opt/android-studio-for-platform/bin"
if [[ -d $HOME/Android/Sdk ]]; then
    export ANDROID_HOME=$HOME/Android/Sdk
    export PATH=$PATH:$ANDROID_HOME/cmdline-tools/latest/bin
    export PATH=$PATH:$ANDROID_HOME/platform-tools
fi
