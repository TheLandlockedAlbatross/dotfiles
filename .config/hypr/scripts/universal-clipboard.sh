#!/bin/bash
# Super+C / Super+V / Super+X: send the copy/paste/cut chord to the focused surface.
#
# Replaces the Omarchy 3 binds (sendshortcut, SHIFT, Insert, activewindow), which
# hit Hyprland's sendshortcut bug: the synthetic modifier or key can stay pressed,
# so the next Super+V does nothing, Insert repeats, or later Ctrl+C/Ctrl+Shift+V
# stop reaching apps (https://github.com/hyprwm/Hyprland/discussions/14099).
# Same workaround Omarchy 4 ships in default/hypr/bindings/clipboard.lua:
# separate down and up sendkeystate events 50 ms apart, Shift/Ctrl+Insert for
# terminals, and Ctrl+V/C/X for everything else. The .conf dispatcher requires a
# window argument (the Lua one can omit it to reach layer-shell panels), so this
# targets activewindow like the old bind did.

action=${1:-paste}

class=$(hyprctl activewindow -j 2>/dev/null | jq -r '.class // ""')
terminal_re='^(Alacritty|kitty|com\.mitchellh\.ghostty|foot|org\.codeberg\.dnkl\.foot|wezterm|org\.omarchy\..*|TUI\..*)$'
is_terminal=false
[[ $class =~ $terminal_re ]] && is_terminal=true

case "$action:$is_terminal" in
  paste:true)  mods=SHIFT key=Insert ;;
  paste:false) mods=CTRL  key=V ;;
  copy:true)   mods=CTRL  key=Insert ;;
  copy:false)  mods=CTRL  key=C ;;
  cut:*)       mods=CTRL  key=X ;;
  *) exit 1 ;;
esac

hyprctl dispatch sendkeystate "$mods, $key, down, activewindow" >/dev/null
sleep 0.05
hyprctl dispatch sendkeystate "$mods, $key, up, activewindow" >/dev/null
