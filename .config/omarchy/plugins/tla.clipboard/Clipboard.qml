import QtQuick
import Quickshell
import Quickshell.Io

// tla.clipboard: the stock clipboard manager with a capture guard.
//
// Nothing of the stock plugin is copied. Its Clipboard.qml is loaded from the
// installed Omarchy, so the picker, history format and watchers follow every
// Omarchy update. The one change is its `captureScript`, handed in as an
// initial property (before the stock component starts its watchers) and
// pointing at guard-capture.sh here, which decides before reading the copy
// and otherwise execs the stock capture.sh.
//
// If a future stock Clipboard.qml stops taking captureScript, the stock
// component is unloaded again at once, so clipboard history stops rather than
// recording guarded copies, and the shell log says so.
Item {
  id: root

  // Injected by the shell's plugin loader; forwarded to the stock component.
  property string omarchyPath: Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy"

  readonly property string stockUrl: "file://" + root.omarchyPath + "/shell/plugins/clipboard/Clipboard.qml"
  readonly property string guardScript: decodeURIComponent(String(Qt.resolvedUrl("guard-capture.sh")).replace(/^file:\/\//, ""))
  readonly property var stock: loader.status === Loader.Ready ? loader.item : null

  readonly property bool opened: stock ? stock.opened === true : false
  function open(payloadJson) { if (stock) stock.open(payloadJson) }
  function close() { if (stock) stock.close() }
  function toggle() { if (stock) stock.toggle() }

  // The stock component reaps watchers that run its own capture.sh; watchers
  // left by an earlier instance of this plugin run the guard, so reap those
  // first, then load the stock component.
  Process {
    id: reap
    command: ["pkill", "-f", "wl-paste .*--watch .*/tla\\.clipboard/guard-capture\\.sh"]
    onExited: loader.setSource(root.stockUrl, {
      omarchyPath: root.omarchyPath,
      captureScript: root.guardScript
    })
  }

  Component.onCompleted: reap.running = true

  Loader {
    id: loader
    anchors.fill: parent
    onStatusChanged: {
      if (status === Loader.Error) console.warn("tla.clipboard: could not load the stock clipboard from " + root.stockUrl)
      else if (status === Loader.Ready && String(item.captureScript) !== root.guardScript) {
        // Never run the stock watchers unguarded: unload, which stops them.
        console.warn("tla.clipboard: stock clipboard did not take the guard capture script; clipboard history is off")
        loader.source = ""
      }
    }
  }
}
