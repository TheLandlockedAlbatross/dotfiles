# Let font ligatures form while typing at the prompt (Ghostty, Fira Code).
# A ligature needs all of its characters in one style, and zsh-syntax-highlighting
# often splits them: in "->" or "=>" the > is a redirection, and at the start of a
# line the first character is an unknown command (bold red). The regexp highlighter
# runs after the main one and paints each operator sequence below in one colour
# (the redirection yellow), so it can join. It has to be a real colour: "none" and
# "fg=default" do not override what the main highlighter set.
if (( ${+ZSH_HIGHLIGHT_HIGHLIGHTERS} )); then
    (( ${ZSH_HIGHLIGHT_HIGHLIGHTERS[(Ie)regexp]} )) || ZSH_HIGHLIGHT_HIGHLIGHTERS+=(regexp)
    typeset -gA ZSH_HIGHLIGHT_REGEXP
    ZSH_HIGHLIGHT_REGEXP+=('(<=>|<-->|-->|<--|<->|->|<-|=>|<=|>=|!==|!=|===|==|=~|!~|\|>|<\||::|&&|\|\||\+\+|<>|>>|<<)' 'fg=yellow')
fi
