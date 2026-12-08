# tla.brief

Clock with an Updates feed. Replaces `omarchy.clock` in `bar.layout.center` of
`~/.config/omarchy/shell.json` (same settings entry, only the id changed).
To go back: set that id to `omarchy.clock`.

## How it extends the stock clock

Nothing is copied from Omarchy. `BarWidget.qml` loads
`$OMARCHY_PATH/shell/plugins/panels/clock/BarWidget.qml` with a Loader at
runtime, forwards the bar-widget contract to it, makes itself the popup's
owner (so the open-panel mark and panel switching work), and, when the stock
popup builds its lazy content, appends `UpdatesSection.qml` to the calendar
column. An Omarchy update changes the clock here as it would on the stock bar.

The graft looks for, by shape rather than id: the child Loader whose source
ends in `Panel.qml`, a child with `loadedContent` and `ensureContent()`, and a
Flickable whose content holds a Column. If a later Omarchy changes that, the
clock and calendar keep working, the Updates section is absent, and the log
says `tla.brief: <what> not found in the stock clock`.

## Feed

`~/.local/state/omarchy/brief/<provider>.json`, contract in the fleet brief.
`read_feed.py` lists and reads (regular files only, 256 KiB per file, 2 MiB
total, 64 providers); `FeedModel.js` validates; a file that breaks a rule is
dropped whole and logged once. Text is always `Text.PlainText`. URLs must be
https on any host, are re-checked before `xdg-open` runs (argv, no shell),
and each row shows the host. `inotifywait` drives live updates; without it a
60 s poll does. Dismissals go to `dismissed.json` (atomic write, newest 2000).

## IPC

    omarchy-shell tla.brief status      # screen, totals, whether the section is grafted
    omarchy-shell tla.brief openUpdates # open the popup with Updates in view
    omarchy-shell tla.brief rescan
    omarchy-shell tla.brief dismiss <id>
    omarchy-shell tla.brief expand <id> # test hook

These route to one bar instance (one monitor), as all shell IPC targets do.

## Tests

    node tests/test_feed.mjs

QML and JS library edits need a shell restart to take effect (the engine
caches them).
