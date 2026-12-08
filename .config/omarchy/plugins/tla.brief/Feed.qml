import QtQuick
import Quickshell
import Quickshell.Io
import "FeedModel.js" as FeedModel

// The brief feed: every <provider>.json in ~/.local/state/omarchy/brief,
// validated, minus what dismissed.json lists. Nothing here knows any
// provider by name.
//
// Reading goes through read_feed.py (lists, caps and reads; never follows a
// symlink) and validation through FeedModel.js. inotifywait wakes a rescan
// on any change in the directory; without it, a slow poll keeps it current.
Item {
  id: feed
  visible: false

  readonly property string dir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/omarchy/brief"
  readonly property string readerPath: decodeURIComponent(String(Qt.resolvedUrl("read_feed.py")).replace(/^file:\/\//, ""))

  property var providers: []
  property var diskDismissed: []
  // Dismissed here but not yet seen back on disk, so a rescan that races
  // the write cannot bring a row back for a moment.
  property var pendingDismissed: []
  readonly property var dismissed: FeedModel.addDismissed(diskDismissed, pendingDismissed)
  readonly property var view: FeedModel.buildView(providers, dismissed)
  readonly property int total: view.total
  readonly property int nobrainers: view.nobrainers
  property bool loaded: false
  property real now: Date.now()

  property var reported: ({})
  property bool rescanQueued: false

  function rescan() {
    if (reader.running) rescanQueued = true
    else reader.running = true
  }

  function warnOnce(name, error, wholeFile) {
    if (feed.reported[name] === error) return
    var next = Object.assign({}, feed.reported)
    next[name] = error
    feed.reported = next
    if (error) console.warn("tla.brief: " + (wholeFile ? "ignoring " : "") + name + ": " + error)
  }

  function apply(text) {
    var out
    try { out = JSON.parse(String(text || "").trim() || "null") } catch (e) { out = null }
    if (!out || typeof out !== "object" || !out.files) return

    var valid = []
    var names = Object.keys(out.files).sort()
    for (var i = 0; i < names.length; i++) {
      var r = FeedModel.validateProvider(names[i], out.files[names[i]])
      feed.warnOnce(names[i], r.error, !r.ok)
      if (r.ok) valid.push(r.value)
    }
    for (var s = 0; s < (out.skipped || []).length; s++)
      feed.warnOnce(String(out.skipped[s]).split(":")[0], String(out.skipped[s]), true)

    var disk = FeedModel.parseDismissed(out.dismissed)
    var onDisk = {}
    for (var d = 0; d < disk.length; d++) onDisk[disk[d]] = true
    feed.pendingDismissed = feed.pendingDismissed.filter(function(id) { return !onDisk[id] })
    feed.diskDismissed = disk
    feed.providers = valid
    feed.now = Date.now()
    feed.loaded = true
    if (!watcher.running) watcher.running = true
  }

  function dismiss(ids) {
    var list = (ids || []).filter(function(id) { return typeof id === "string" })
    if (list.length === 0) return
    feed.pendingDismissed = FeedModel.addDismissed(feed.pendingDismissed, list)
    dismissedFile.setText(JSON.stringify(feed.dismissed) + "\n")
  }

  Component.onCompleted: rescan()

  Process {
    id: reader
    command: ["python3", "-I", "-S", feed.readerPath, feed.dir]
    stdout: StdioCollector {
      onStreamFinished: feed.apply(text)
    }
    stderr: StdioCollector {
      onStreamFinished: if (String(text).trim()) console.warn("tla.brief: reader: " + String(text).trim())
    }
    onExited: {
      if (feed.rescanQueued) {
        feed.rescanQueued = false
        Qt.callLater(feed.rescan)
      }
    }
  }

  Process {
    id: watcher
    command: ["inotifywait", "-m", "-q", "-e", "close_write,moved_to,moved_from,delete,create,attrib", "--format", "%f", feed.dir]
    stdout: SplitParser {
      onRead: function(line) { settle.restart() }
    }
    onExited: watcherRetry.start()
  }

  // Providers write a temp file then rename it; one rescan covers the pair.
  Timer {
    id: settle
    interval: 150
    onTriggered: feed.rescan()
  }

  Timer {
    id: watcherRetry
    interval: 10000
    onTriggered: if (feed.loaded && !watcher.running) watcher.running = true
  }

  // Ages on the rows, and the fallback when inotifywait is not there.
  Timer {
    interval: 60000
    running: true
    repeat: true
    onTriggered: {
      feed.now = Date.now()
      if (!watcher.running) feed.rescan()
    }
  }

  FileView {
    id: dismissedFile
    path: feed.dir + "/dismissed.json"
    atomicWrites: true
    blockLoading: false
    printErrors: false
    watchChanges: false
  }
}
