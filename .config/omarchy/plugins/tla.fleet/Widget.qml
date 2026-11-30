import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Fleet indicator, driven by `fleet status --json` (~/.cache/fleet/fleet-contract.md).
//   ship + N     fleets running in the hidden herdr session "fleet"; with
//                "count": "chats" on this widget's shell.json entry, N is the
//                number of piloted chats instead. No fleets: the ship dims and
//                its number goes away.
// Piloted and independent chat counts and the per-fleet breakdown live in the
// tooltip. The state is re-read every 10 s and whenever the pointer enters.
// click        open the fleet session to watch it (`fleet attach`)
BarWidget {
  id: root
  moduleName: "tla.fleet"

  readonly property bool countChats: setting("count", "fleets") === "chats"

  property bool available: false
  property int fleets: 0
  property int piloted: 0
  property int independent: 0
  property string tip: ""

  readonly property string shipGlyph: ""
  readonly property string cli: "\"$HOME/.local/bin/fleet\""

  readonly property int count: countChats ? piloted : fleets
  readonly property bool quiet: !available || fleets === 0

  function refresh() { if (!statusProc.running) statusProc.running = true }
  function shown(n) { return n > 99 ? "99+" : String(n) }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  IpcHandler {
    target: "tla.fleet"
    function refresh(): void { root.broadcast("refresh") }
  }

  Process {
    id: statusProc
    command: ["bash", "-c", root.cli + " status --json 2>/dev/null"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var data = JSON.parse(text)
          root.fleets = Math.max(0, Number(data.fleet_count) || 0)
          root.piloted = Math.max(0, Number(data.piloted) || 0)
          root.independent = Math.max(0, Number(data.independent) || 0)
          root.tip = String(data.tooltip || "")
          root.available = true
        } catch (e) {
          root.available = false
          root.tip = ""
        }
      }
    }
  }

  // Fleets change only when a pilot spawns or stops chats, so a slow poll is
  // enough; hovering refreshes at once so the tooltip is current.
  Timer {
    interval: 10000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // Sized like the stock status icons right of the clock (weather, updates):
  // caption-size glyphs in the bar's own foreground.
  readonly property color ink: button.foreground

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    // Horizontal: 5.5 units of space left of the ship so the hover-revealed
    // indicators keep their distance, 7.5 right of the count before the lock.
    fixedWidth: vertical ? -1 : content.width + Style.spaceReal(13)
    fixedHeight: vertical ? content.height + Style.spaceReal(6) * 2 : -1
    tooltipText: !root.available
      ? "fleet status unavailable\nclick: open the fleet session"
      : (root.fleets === 0 ? "no fleets"
          : (root.fleets === 1 ? "1 fleet" : root.fleets + " fleets")
            + ", " + (root.piloted === 1 ? "1 piloted chat" : root.piloted + " piloted chats"))
        + (root.tip ? "\n" + root.tip : "\n" + root.independent + " independent chats")
        + "\nclick: watch the fleets"
    onTooltipHoveredChanged: if (tooltipHovered) root.refresh()
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.LeftButton && root.bar)
        root.bar.run("omarchy-launch-terminal " + root.cli + " attach")
    }

    Row {
      id: content
      anchors.verticalCenter: parent.verticalCenter
      anchors.horizontalCenter: button.vertical ? parent.horizontalCenter : undefined
      anchors.left: button.vertical ? undefined : parent.left
      anchors.leftMargin: Style.spaceReal(5.5)
      spacing: Style.spaceReal(2)
      opacity: root.quiet ? 0.4 : 1

      Text {
        anchors.verticalCenter: parent.verticalCenter
        text: root.shipGlyph
        font.family: button.fontFamily
        font.pixelSize: Style.font.caption
        color: root.ink
        renderType: Text.NativeRendering
      }
      Text {
        visible: !root.quiet
        anchors.verticalCenter: parent.verticalCenter
        text: root.shown(root.count)
        font.family: button.fontFamily
        font.pixelSize: Style.font.caption
        color: root.ink
        renderType: Text.NativeRendering
      }
    }
  }
}
