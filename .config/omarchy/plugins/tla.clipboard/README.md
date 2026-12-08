# tla.clipboard

Replaces `omarchy.clipboard` (manifest `omarchy.clonedFrom`; shell.json has
`tla.clipboard` in `plugins[]` and `omarchy.clipboard` in `disabledPlugins[]`).
Super+Ctrl+V and `omarchy-shell shell summon omarchy.clipboard` resolve here.

Nothing of the stock plugin is copied. `Clipboard.qml` loads the installed
`$OMARCHY_PATH/shell/plugins/clipboard/Clipboard.qml` and hands it one initial
property, `captureScript` = `guard-capture.sh`. The guard decides before the
copy is read; when it lets a copy through it `exec`s the installed stock
`capture.sh` unchanged, so picker, history format and capture all follow
Omarchy updates. If a future stock component stops taking `captureScript`,
the wrapper unloads it (history off, logged) rather than run it unguarded.

Guarded, nothing read or written: wl-paste state other than `data`
(sensitive, nil, clear), an offer listing `x-kde-passwordManagerHint`, a
focused window whose class or initialClass is in `guarded-classes.conf`
(default Bitwarden, read on every copy), or `hyprctl` failing (fail closed).

Tests: `python3 -I tests/test_guard.py` (fake hyprctl, wl-paste and stock
capture; checks the stdin file offset to prove nothing was read).

To go back to stock: remove `tla.clipboard` from `plugins[]` and
`omarchy.clipboard` from `disabledPlugins[]`, then restart the shell.
