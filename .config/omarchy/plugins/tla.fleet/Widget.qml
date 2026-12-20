import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// Fleet indicator, driven by `fleet status --json` (~/.cache/fleet/fleet-contract.md).
//   ship + two small numbers: pilots (superscript) and all fleet agents,
//                pilots plus piloted chats (subscript), both inside the ship's
//                height. No fleets: the ship dims and the numbers go away.
// Piloted and independent chat counts and the per-fleet breakdown live in the
// tooltip. The state is re-read every 10 s and whenever the pointer enters.
// click        open the fleet session to watch it (`fleet attach`)
BarWidget {
  id: root
  moduleName: "tla.fleet"

  property bool available: false
  property int fleets: 0
  property int piloted: 0
  property int pilots: 0
  property int independent: 0
  property string tip: ""

  readonly property string shipGlyph: ""
  readonly property string cli: "\"$HOME/.local/bin/fleet\""

  readonly property int agents: pilots + piloted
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
          root.pilots = Math.max(0, Number(data.pilots) || root.fleets)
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

  // The ship is drawn at the stock bar icon size. Right of it, in small type:
  // pilots as a superscript (level with the ship's top) and all fleet agents
  // (pilots plus the chats they pilot) as a subscript (level with its bottom).
  readonly property color ink: button.foreground
  readonly property int glyphPx: Style.bar.iconFont
  // Face for the two numbers when there is room to typeset them.
  readonly property string digitFamily: "Liberation Sans"

  // 4x6 pixel digits, one Rectangle per lit pixel, sized in screen pixels.
  component PixelDigits: Item {
    id: pd
    property string text: ""
    readonly property real cell: scripts.cell
    readonly property var glyphs: ({
      "0": [6, 9, 9, 9, 9, 6],   "1": [2, 6, 2, 2, 2, 7],
      "2": [6, 9, 1, 2, 4, 15],  "3": [14, 1, 6, 1, 1, 14],
      "4": [2, 6, 10, 15, 2, 2], "5": [15, 8, 14, 1, 1, 14],
      "6": [6, 8, 14, 9, 9, 6],  "7": [15, 1, 2, 2, 4, 4],
      "8": [6, 9, 6, 9, 9, 6],   "9": [6, 9, 9, 7, 1, 6],
      "+": [0, 2, 7, 2, 0, 0]
    })
    readonly property var cells: {
      var out = []
      for (var i = 0; i < text.length; i++) {
        var rows = glyphs[text[i]]
        if (!rows) continue
        for (var r = 0; r < 6; r++)
          for (var c = 0; c < 4; c++)
            if (rows[r] & (8 >> c)) out.push({ x: i * 5 + c, y: r })
      }
      return out
    }
    width: Math.max(0, text.length * 5 - 1) * cell
    height: 6 * cell
    Repeater {
      model: pd.cells
      Rectangle {
        required property var modelData
        x: modelData.x * pd.cell
        y: modelData.y * pd.cell
        width: pd.cell
        height: pd.cell
        color: root.ink
        antialiasing: false
      }
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    // Horizontal: 5.5 units of space left of the ship so the hover-revealed
    // indicators keep their distance, 7.5 right of the counts before the lock.
    fixedWidth: vertical ? -1 : content.width + Style.spaceReal(13)
    fixedHeight: vertical ? content.height + Style.spaceReal(6) * 2 : -1
    tooltipText: !root.available
      ? "fleet status unavailable\nclick: open the fleet session"
      : (root.fleets === 0 ? "no fleets"
          : (root.pilots === 1 ? "1 pilot" : root.pilots + " pilots")
            + ", " + (root.agents === 1 ? "1 agent in all" : root.agents + " agents in all"))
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

      // The ship sits in a box of its own size so it can be nudged by a
      // fraction of a pixel onto a whole screen pixel: its baseline row is
      // then known, and the numbers can be lined up with its real top and bottom.
      Item {
        id: shipBox
        anchors.verticalCenter: parent.verticalCenter
        width: ship.implicitWidth
        height: ship.implicitHeight
        Text {
          id: ship
          y: scripts.shipFy
          text: root.shipGlyph
          font.family: button.fontFamily
          font.pixelSize: root.glyphPx
          color: root.ink
          renderType: Text.NativeRendering
        }
      }
      // Both numbers sit inside the ship's inked height: pilots flush with the
      // top of the ship, all agents flush with its bottom, one screen pixel
      // between them. With 7 or more screen pixels per number (9 each at 1.6
      // scale, 7 each at 1.25) they are set in a bold sans face; with less,
      // antialiased type turns to mush, so they fall back to the 4x6 pixel font.
      Item {
        id: scripts
        visible: !root.quiet
        anchors.verticalCenter: parent.verticalCenter
        width: typeset ? Math.max(supText.implicitWidth, subText.implicitWidth)
                       : Math.max(sup.width, sub.width)
        height: shipBox.height

        // The window's own ratio (1.25, 1.6); Screen.devicePixelRatio rounds up to 2.
        readonly property var win: scripts.QsWindow.window
        readonly property real dpr: (win && win.devicePixelRatio > 0) ? win.devicePixelRatio : (Screen.devicePixelRatio || 1)

        // TextMetrics rounds to whole logical pixels, which at 1.6 scale put the
        // lower number two screen pixels under the ship. Measured at 16 times
        // the size, the error stays under a tenth of a pixel.
        TextMetrics { id: shipInk; font.family: ship.font.family; font.pixelSize: root.glyphPx * 16; text: root.shipGlyph }
        readonly property real inkAbove: -shipInk.tightBoundingRect.y / 16 * dpr
        readonly property real inkBelow: (shipInk.tightBoundingRect.y + shipInk.tightBoundingRect.height) / 16 * dpr

        // This item's position in the window (the ship's box has the same top).
        // The renderer draws a Text with its top on the nearest screen pixel
        // row and its baseline a whole number of rows below that (measured at
        // 1.6 scale), so each Text here is put exactly on a row and its
        // baseline row follows from baseRows().
        property real ox: 0
        property real oy: 0
        property int shipTopPx: 0
        readonly property real shipFy: shipTopPx / dpr - oy
        readonly property int shipBasePx: shipTopPx + baseRows(ship)
        function baseRows(t) { return Math.round(t.baselineOffset * dpr) }
        function settle() {
          var p = scripts.mapToItem(null, 0, 0)
          ox = p.x
          oy = p.y
          shipTopPx = Math.round(p.y * dpr)
        }
        onDprChanged: settleTimer.restart()
        onXChanged: settleTimer.restart()
        onWidthChanged: settleTimer.restart()
        onHeightChanged: settleTimer.restart()
        Component.onCompleted: settleTimer.restart()
        Timer { id: settleTimer; interval: 50; onTriggered: scripts.settle() }

        // The ship's ink as whole screen pixel rows, rounded inward: the
        // numbers use rows topPx up to, not including, bottomPx.
        readonly property int topPx: Math.ceil(shipBasePx - inkAbove - 0.3)
        readonly property int bottomPx: Math.floor(shipBasePx + inkBelow + 0.3)
        readonly property int budget: Math.max(0, bottomPx - topPx)
        function localY(px) { return px / dpr - oy }
        readonly property real fx: Math.round(ox * dpr) / dpr - ox

        // Typeset numbers: digit height in screen pixels, and the font size
        // (whole logical pixels) whose digits come closest without exceeding it.
        readonly property int digitPx: Math.floor((budget - 1) / 2)
        readonly property bool typeset: digitPx >= 7
        TextMetrics { id: digitInk; font.family: root.digitFamily; font.weight: Font.Bold; font.pixelSize: 200; text: "0123456789" }
        readonly property real capRatio: Math.max(0.3, -digitInk.tightBoundingRect.y / 200)
        readonly property int digitFont: {
          var exact = digitPx / dpr / capRatio
          var near = Math.round(exact)
          return Math.max(1, near * dpr * capRatio <= digitPx + 0.35 ? near : Math.floor(exact))
        }
        readonly property int digitRows: Math.ceil(digitFont * dpr * capRatio - 0.35)

        // Pixel font: one font pixel in whole screen pixels, two 6-row numbers plus a gap.
        readonly property real cell: Math.max(1, Math.floor((budget - 2) / 12)) / dpr

        Text {
          id: supText
          visible: scripts.typeset
          x: scripts.fx
          y: scripts.localY(scripts.topPx + scripts.digitRows - scripts.baseRows(supText))
          text: root.shown(root.pilots)
          font.family: root.digitFamily
          font.weight: Font.Bold
          font.pixelSize: scripts.digitFont
          color: root.ink
          renderType: Text.NativeRendering
        }
        Text {
          id: subText
          visible: scripts.typeset
          x: scripts.fx
          y: scripts.localY(scripts.bottomPx - scripts.baseRows(subText))
          text: root.shown(root.agents)
          font.family: root.digitFamily
          font.weight: Font.Bold
          font.pixelSize: scripts.digitFont
          color: root.ink
          renderType: Text.NativeRendering
        }

        PixelDigits {
          id: sup
          visible: !scripts.typeset
          x: scripts.fx
          y: scripts.localY(scripts.topPx)
          text: root.shown(root.pilots)
        }
        PixelDigits {
          id: sub
          visible: !scripts.typeset
          x: scripts.fx
          y: scripts.localY(scripts.bottomPx) - height
          text: root.shown(root.agents)
        }
      }
    }
  }
}
