# Show the text cursor again at every prompt. A full-screen program (Claude Code, an
# editor, a pager) that hides it and then exits or is killed without restoring it would
# otherwise leave the terminal or tmux pane with no cursor until something re-shows it.
_tla_show_cursor() { print -n '\e[?25h' }
autoload -Uz add-zsh-hook
add-zsh-hook precmd _tla_show_cursor
