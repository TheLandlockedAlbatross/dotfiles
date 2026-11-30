# Xmodmap: only where xmodmap is installed and an X display is up (skipped on machines without it)
if (( $+commands[xmodmap] )) && [[ -n "${DISPLAY}" ]]; then
    if [[ ! -s ~/.Xmodmap ]]; then
        xmodmap -pke > ~/.Xmodmap
    fi
    xmodmap ~/.Xmodmap
fi
