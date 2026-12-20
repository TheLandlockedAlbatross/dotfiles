import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Port of the waybar custom/network module: reuses network-vpn.sh verbatim
// (it emits {"text","tooltip","class"}); pango <span> coloring is stripped
// and replaced with the same state colors applied natively. Refresh cadence
// follows the poll-rate widget's state file.
BarWidget {
  id: root
  moduleName: "tla.vpn"

  property string icon: ""
  property string tip: ""
  property string stateClass: ""
  property int pollMs: 1000
  readonly property color vpnColor: stateClass === "vpn-connected" ? "#88bb88"
                                  : stateClass === "vpn-tunnel" ? "#e8912d"
                                  : "#bb5555"

  // The big network icon at the top of the stock drop-down takes the same
  // colour as the bar icon. The panel builds its content on first open, so
  // this runs whenever that content appears: the icon is the one Text that
  // shows the panel's glyph at display size.
  function findHeroIcon(node, depth) {
    if (!node || depth > 12) return null
    if (node.text !== undefined && node.font !== undefined && netPanel.item
        && node.text === netPanel.item.icon && node.font.pixelSize === Style.font.display) return node
    var kids = node.children || []
    for (var i = 0; i < kids.length; i++) {
      var hit = findHeroIcon(kids[i], depth + 1)
      if (hit) return hit
    }
    return null
  }
  function tintHeroIcon(content) {
    var hero = findHeroIcon(content, 0)
    if (!hero) return
    var panel = netPanel.item
    hero.color = Qt.binding(function() {
      if (panel.restricted) return root.bar ? root.bar.urgent : root.vpnColor
      return root.stateClass !== "" ? root.vpnColor : (root.bar ? root.bar.foreground : root.vpnColor)
    })
  }

  function refresh() {
    if (!statusProc.running) statusProc.running = true
    if (!rateProc.running) rateProc.running = true
  }

  visible: icon !== ""
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  IpcHandler {
    target: "tla.vpn"
    function refresh(): void { root.broadcast("refresh") }
    function togglePanel(): void { if (netPanel.item) netPanel.item.toggle() }
  }

  Process {
    id: statusProc
    command: ["bash", "-lc", "\"$HOME/.config/waybar/network-vpn.sh\""]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var data = JSON.parse(text)
          root.icon = String(data.text || "").replace(/<[^>]*>/g, "")
          root.tip = String(data.tooltip || "")
          root.stateClass = String(data["class"] || "")
        } catch (e) {}
      }
    }
  }

  Process {
    id: rateProc
    command: ["bash", "-lc", "\"$HOME/.config/waybar/poll-rate.sh\" value"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var v = parseFloat(text)
        if (!isNaN(v) && v > 0) root.pollMs = Math.max(100, Math.round(v * 1000))
      }
    }
  }

  Timer {
    interval: root.pollMs
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // Omarchy's own network glyph (the stock panel hosted below works it out),
    // in this widget's VPN colours; the script's glyph until that panel loads.
    text: netPanel.item && netPanel.item.icon ? netPanel.item.icon : root.icon
    tooltipText: root.tip
    active: root.stateClass !== ""
    useActiveColor: true
    activeColor: root.vpnColor
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) {
        if (root.bar) root.bar.run("\"$HOME/.config/waybar/network-vpn-incognito.sh\"")
      } else if (mouseButton === Qt.RightButton) {
        if (root.bar) root.bar.run("\"$HOME/.config/waybar/network-vpn-action.sh\" toggle")
      } else if (netPanel.item) {
        netPanel.item.toggle()
      }
    }
  }

  // The stock omarchy.network widget is not in the bar (this widget shows its
  // icon and replaces it; having both puts the network there twice), so `omarchy-shell shell toggle omarchy.network` has no widget
  // to summon. Host the stock panel here instead: its popup anchors to its own
  // (hidden) button, which sits exactly under this widget's button.
  Loader {
    id: netPanel
    anchors.fill: parent
    z: -1
    source: "file:///usr/share/omarchy/shell/plugins/panels/network/Panel.qml"
    onLoaded: {
      item.bar = Qt.binding(function() { return root.bar })
      for (var i = 0; i < item.children.length; i++) {
        var c = item.children[i]
        if (c.slotSize !== undefined) { c.opacity = 0; c.enabled = false }
      }
      // The KeyboardPanel is not a visual child, so it is in data, not children.
      var data = item.data || []
      for (var j = 0; j < data.length; j++) {
        var d = data[j]
        if (d && "loadedContent" in d) {
          (function(kp) {
            kp.loadedContentChanged.connect(function() { root.tintHeroIcon(kp.loadedContent) })
            root.tintHeroIcon(kp.loadedContent)
          })(d)
        }
      }
    }
  }

  // Wheel-only overlay: scroll cycles VPN relay like the waybar module did.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.NoButton
    onWheel: function(wheel) {
      var dir = wheel.angleDelta.y > 0 ? "next" : "prev"
      if (root.bar) root.bar.run("\"$HOME/.config/waybar/network-vpn-action.sh\" " + dir)
    }
  }
}
