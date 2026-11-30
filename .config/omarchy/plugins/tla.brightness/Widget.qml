import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Ui

// Port of the waybar custom/screen-brightness module (Omarchy 3) for
// the omarchy 4 shell bar. Shows whatever ~/.config/waybar/screen-brightness.sh
// prints ("<icon> NN%", icon in three tiers by level) and drives the same
// step/cycle helpers the keybinds use.
//   scroll up/down = ±1    left = -10    right = +10    middle = display off
BarWidget {
  id: root
  moduleName: "tla.brightness"

  // Each bar surface shows and drives its own display. Under waybar the scripts
  // got this from WAYBAR_OUTPUT_NAME; without it every bar fell back to the
  // focused monitor and they all showed the same number. Same lookup as
  // tla.workspaces: window screen, then the bar's slot, then focused.
  readonly property string screenName: {
    var w = QsWindow.window
    if (w && w.screen && w.screen.name) return String(w.screen.name)
    if (root.bar && root.bar.slotScreenName && root.parent) {
      var n = root.bar.slotScreenName(root.parent)
      if (n) return n
    }
    return Hyprland.focusedMonitor ? String(Hyprland.focusedMonitor.name || "") : ""
  }
  // Shell-quoted env prefix for every script this widget runs.
  readonly property string envPrefix: screenName !== ""
    ? "WAYBAR_OUTPUT_NAME='" + screenName.replace(/'/g, "") + "' " : ""
  onScreenNameChanged: { root.holdUntil = 0; refresh() }

  property string label: ""
  property string tip: ""
  readonly property bool has: label !== ""

  function refresh() { if (!readProc.running) readProc.running = true }
  // Move the shown percentage (and its tier icon) at once, then let the helper
  // do the real change; polls are ignored briefly so a stale read can't snap
  // the number back. max comes from the script (100 unless the machine caps it).
  property int max: 100
  property double holdUntil: 0
  // Same three tiers as brightness_icon in brightness-lib.sh.
  function iconFor(v) { return v < 34 ? "\udb80\udcde" : (v < 67 ? "\udb80\udcdf" : "\udb80\udce0") }
  function bump(delta) {
    var m = root.label.match(/^(\S+)(\s+)(\d+)%\s*$/)
    if (m) {
      var v = parseInt(m[3], 10) + delta
      // Clicks (|delta| >= 10) land on the nearest multiple of 5, like internal_dim.
      if (Math.abs(delta) >= 10 && v > 0) v = Math.floor((v + 2) / 5) * 5
      v = Math.max(0, Math.min(root.max, v))
      // The moon (dimming below the backlight floor) keeps its own icon.
      var sun = /^[\udb80][\udcde-\udce0]$/.test(m[1])
      root.label = (sun ? iconFor(v) : m[1]) + m[2] + v + "%"
    }
    root.holdUntil = Date.now() + 800
  }
  function run(cmd) {
    if (root.bar) root.bar.run(root.envPrefix + cmd)
    refreshSoon.restart()
  }

  visible: has
  implicitWidth: has ? button.implicitWidth : 0
  implicitHeight: button.implicitHeight

  IpcHandler {
    target: "tla.brightness"
    function refresh(): void { root.broadcast("refresh") }
  }

  Process {
    id: readProc
    command: ["bash", "-c", root.envPrefix + "\"$HOME/.config/waybar/screen-brightness.sh\""]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (Date.now() < root.holdUntil) return
        try {
          var data = JSON.parse(text)
          root.label = String(data.text || "").replace(/<[^>]*>/g, "")
          root.tip = String(data.tooltip || "")
          root.max = data.max > 0 ? data.max : 100
        } catch (e) {}
      }
    }
  }

  // The old module polled every second; keep that so key presses show up.
  Timer {
    interval: 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    id: refreshSoon
    interval: 900
    onTriggered: root.refresh()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.label
    fontSize: Style.bar.iconFont
    tooltipText: root.tip + "\nscroll ±1  ·  click -10  ·  right-click +10  ·  middle: display off"
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) { root.bump(10); root.run("\"$HOME/.config/waybar/cycle-brightness.sh\" 10") }
      else if (mouseButton === Qt.MiddleButton) root.run("\"$HOME/.config/waybar/screen-display-toggle.sh\"")
      else { root.bump(-10); root.run("\"$HOME/.config/waybar/cycle-brightness.sh\" -10") }
    }
  }

  // WidgetButton has no wheel handler; overlay one for the ±1 steps.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.NoButton
    onWheel: function(wheel) {
      root.bump(wheel.angleDelta.y > 0 ? 1 : -1)
      root.run("\"$HOME/.config/waybar/step-brightness.sh\" " + (wheel.angleDelta.y > 0 ? "+1" : "-1"))
    }
  }
}
