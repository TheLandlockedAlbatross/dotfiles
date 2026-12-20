import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "WorkspaceModel.js" as Model

// Clone of omarchy.workspaces adapted for the 40-workspace decade-per-monitor
// layout: each bar lists only the workspaces bound to its own monitor, shows
// the position digit within the decade (11-20 -> 1..0), and highlights the
// focused workspace with the theme accent color instead of the 󱓻 block glyph
// (the ethereal-extended "no active icon" convention from the waybar days).
//
// Borrowed workspaces: workspace-map.sh gives every display a decade for good
// (slot table in ~/.local/state/hypr/workspace-map-slots). When a display is
// unplugged its decade moves to a survivor; those workspaces are drawn in the
// theme's urgent (red) color with their full number, an accent underline when
// focused, and a tooltip saying whose they are and why they are here.
//
// Labels: every display reads 1 2 ... 9 0 by default. To show the real
// workspace numbers instead (11, 12, ...), set "labels": "number" on this
// widget's entry in shell.json:  { "id": "tla.workspaces", "labels": "number" }
BarWidget {
  id: root
  moduleName: "tla.workspaces"

  // The bar's own window screen. QsWindow.window can come back null for a
  // plugin widget (seen on Omarchy 4.0.6), which used to hide every digit, so
  // fall back to the bar's slot lookup and finally to Hyprland's focused monitor.
  readonly property string screenName: {
    var w = QsWindow.window
    if (w && w.screen && w.screen.name) return String(w.screen.name)
    if (root.bar && root.bar.slotScreenName && root.parent) {
      var n = root.bar.slotScreenName(root.parent)
      if (n) return n
    }
    return Hyprland.focusedMonitor ? String(Hyprland.focusedMonitor.name || "") : ""
  }

  // "position" (default) or "number"; see the header.
  readonly property string labelStyle: Model.labelStyle(setting("labels", "position"))

  readonly property string stateDir: Quickshell.env("HOME") + "/.local/state/hypr"
  property var slots: ({})
  property string mode: "decade"

  FileView {
    path: root.stateDir + "/workspace-map-slots"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.slots = Model.parseSlots(text())
    onLoadFailed: root.slots = ({})
  }

  FileView {
    path: root.stateDir + "/workspace-map-mode"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.mode = Model.parseMode(text())
    onLoadFailed: root.mode = "decade"
  }

  // Monitor descriptions come from lastIpcObject, which Quickshell fills only
  // after a monitors query; ask for one at start.
  Component.onCompleted: Hyprland.refreshMonitors()
  // A freshly started shell has no focused workspace until Hyprland sends a
  // workspace event, so the current digit stays unhighlighted until the first
  // switch. Query once more shortly after start to fill it in.
  Timer {
    interval: 700
    running: true
    onTriggered: { Hyprland.refreshWorkspaces(); Hyprland.refreshMonitors() }
  }

  // True on the bar of the monitor that has focus (and on a bar whose screen
  // is unknown, since screenName then falls back to the focused monitor).
  readonly property bool onFocusedMonitor:
    Hyprland.focusedMonitor !== null && String(Hyprland.focusedMonitor.name || "") === root.screenName

  // Events that leave Quickshell's monitor or workspace lists stale (see
  // Model.needsRefresh) ask Hyprland again. workspace-map.sh moves a whole
  // decade at once, one moveworkspacev2 per workspace, so requests within
  // 50 ms share one query.
  Timer {
    id: refreshSoon
    interval: 50
    onTriggered: { Hyprland.refreshMonitors(); Hyprland.refreshWorkspaces() }
  }
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (Model.needsRefresh(event ? event.name : "", root.onFocusedMonitor, event ? event.data : undefined)) refreshSoon.restart()
    }
  }

  function monitorDescription(monitor) {
    return monitor && monitor.lastIpcObject && monitor.lastIpcObject.description
      ? String(monitor.lastIpcObject.description) : ""
  }

  readonly property var connectedDescriptions: {
    var list = []
    var values = Hyprland.monitors.values
    for (var i = 0; i < values.length; i++) {
      var d = monitorDescription(values[i])
      if (d) list.push(d)
    }
    return list
  }

  function monitorWorkspaceIds() {
    var ids = []
    var values = Hyprland.workspaces.values
    // With one monitor every workspace lives on it; skip the name match.
    var filter = root.screenName !== "" && Hyprland.monitors.values.length > 1
    for (var i = 0; i < values.length; i++) {
      var ws = values[i]
      if (!(ws.id > 0)) continue  // special/named, or a key Quickshell could not parse
      if (!filter || (ws.monitor && ws.monitor.name === root.screenName)) ids.push(ws.id)
    }
    var f = Hyprland.focusedWorkspace
    if (ids.length === 0 && f && f.id > 0) ids.push(f.id)  // false for NaN too
    ids.sort(function(a, b) { return a - b })
    return ids
  }

  function workspaceById(id) {
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      if (values[i].id === id) return values[i]
    }
    return null
  }

  function placementOf(workspace) {
    if (!workspace) return { displaced: false, owner: "", ownerConnected: false }
    return Model.placement(workspace.id, monitorDescription(workspace.monitor), root.slots, root.mode,
                           root.connectedDescriptions)
  }

  function focusWorkspace(id) {
    if (root.bar) root.bar.run("hyprq dispatch workspace " + id)
  }

  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    columns: root.vertical ? 1 : Math.max(1, root.monitorWorkspaceIds().length)
    columnSpacing: root.vertical ? 0 : Style.space(1)
    rowSpacing: root.vertical ? Style.space(2) : 0

    Repeater {
      model: root.monitorWorkspaceIds()

      WidgetButton {
        id: button
        required property int modelData

        readonly property var workspace: root.workspaceById(modelData)
        readonly property bool occupied: workspace !== null && workspace.toplevels.values.length > 0
        readonly property bool focused: Hyprland.focusedWorkspace !== null && Hyprland.focusedWorkspace.id === modelData
        readonly property var place: root.placementOf(workspace)
        readonly property bool displaced: place.displaced

        bar: root.bar
        text: Model.label(modelData, displaced, 0, root.labelStyle)
        active: focused
        useActiveColor: true
        // Qualified: bare Color resolved to undefined here on Omarchy 4.0.6,
        // which left the focused digit with no colour (invisible).
        activeColor: displaced ? Commons.Color.urgent : Commons.Color.accent
        foreground: displaced ? Commons.Color.urgent : (root.bar ? root.bar.barForeground : Commons.Color.foreground)
        tooltipText: Model.tooltip(modelData, place)
        opacity: occupied || focused ? 1 : 0.5
        horizontalMargin: 6
        verticalPadding: 6
        fixedWidth: root.vertical ? root.barSize : Style.space(20)
        fixedHeight: root.barSize
        onPressed: function() { root.focusWorkspace(modelData) }

        // Red already says "borrowed", so focus on a borrowed workspace is
        // marked with a short accent underline instead of the accent text.
        Rectangle {
          visible: button.displaced && button.focused
          width: Math.round(button.width * 0.4)
          height: Math.max(2, Math.round(Style.spaceReal(0.5)))
          radius: height / 2
          color: Commons.Color.accent
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.bottom: parent.bottom
          anchors.bottomMargin: Math.round(button.height * 0.14)
        }
      }
    }
  }
}
