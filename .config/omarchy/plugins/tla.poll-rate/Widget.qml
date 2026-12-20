import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Port of the waybar custom/poll-rate module. The value (seconds) now governs
// how often the script-driven bar widgets (tla.vpn) re-run their scripts.
// Click opens a panel anchored under the icon with a slider over the rates.
// Drawn as a small speedometer with the number under it; the gauge glyph it used
// before is Omarchy's own icon for speed.
BarWidget {
  id: root
  moduleName: "tla.poll-rate"

  property string value: ""
  property var steps: []            // from `poll-rate.sh steps`
  property bool opened: false
  readonly property int index: Math.max(0, steps.indexOf(value))   // where the current rate is in steps
  // The slider covers the fine steps up to 10; the tens above it are buttons.
  readonly property int sliderMax: Math.max(1, steps.indexOf("10"))
  readonly property var tens: steps.filter(function(x) { return parseFloat(x) >= 10 })

  // Three characters wherever the value allows: 1 -> "1.0", 0.1 -> "0.1",
  // 0.15 -> ".15", 2.5 -> "2.5"; 10, 30 and 60 stay as they are.
  function fmt(raw) {
    var v = parseFloat(raw)
    if (isNaN(v)) return ""
    if (v >= 10) return String(Math.round(v))
    var t = v.toFixed(2).replace(/0$/, "")
    return t.length > 3 ? t.replace(/^0/, "") : t
  }
  function open() { opened = true }
  function close() { opened = false }
  function toggle() { if (opened) close(); else open() }
  // Shown at once; the script runs when the slider has stopped moving, so a
  // drag or a spin of the wheel is one write, not one per step.
  function setIndex(i) {
    if (steps.length === 0) return
    value = String(steps[Math.max(0, Math.min(steps.length - 1, Math.round(i)))])
    commit.restart()
  }
  function nudge(by) { setIndex(index + by) }
  Timer {
    id: commit
    interval: 200
    onTriggered: if (root.bar) root.bar.run("\"$HOME/.config/waybar/poll-rate.sh\" set " + root.value)
  }

  function refresh() {
    if (!valueProc.running) valueProc.running = true
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  IpcHandler {
    target: "tla.poll-rate"
    function refresh(): void { root.broadcast("refresh") }
    function toggle(): void { root.toggle() }
  }

  Process {
    id: valueProc
    command: ["bash", "-lc", "\"$HOME/.config/waybar/poll-rate.sh\" value"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { if (!commit.running) root.value = text.trim() }
    }
  }

  Process {
    id: stepsProc
    running: true
    command: ["bash", "-lc", "\"$HOME/.config/waybar/poll-rate.sh\" steps"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { root.steps = text.trim().split(/\s+/).filter(function(x) { return x !== "" }) }
    }
  }

  Timer {
    interval: 5000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // ---------- Bar icon: speedometer, number under the dial ----------
  // A half circle with a red needle from its centre: straight up at 1.0 s,
  // leaning left for quicker rates and right for slower ones (log scale:
  // 0.1 s and 60 s are the two ends), with a white tick on the rim where it
  // points. The number sits under the dial in
  // small figures and always takes the same three-character field (0.1 .25
  // 0.5 1.0 9.0 10 30 60), so the icon never changes size.
  readonly property color needleColor: "#e0564f"
  readonly property real seconds: {
    var v = parseFloat(value)
    return isNaN(v) || v <= 0 ? 1 : v
  }
  readonly property string shown: value === "" ? "" : fmt(value)
  // Degrees from straight up; negative is left.
  readonly property real angle: {
    var v = Math.max(0.1, Math.min(60, seconds))
    var t = v < 1 ? -Math.log(v) / Math.log(0.1) : Math.log(v) / Math.log(60)
    return t * 72
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    labelVisible: false
    hasVisualContent: true
    fontSize: Style.bar.iconFont
    fixedWidth: vertical ? -1 : Math.round(glyph.width + Style.bar.iconSlot - Style.bar.iconCanvas)
    fixedHeight: vertical ? Style.bar.iconSlot : -1
    tooltipText: "Poll rate: script-driven bar widgets refresh every " + root.value + " s\nscroll: one increment  ·  click: slider"
    onPressed: function() { root.toggle() }

    Item {
      id: glyph
      readonly property color ink: button.foreground
      readonly property real dpr: {
        var w = QsWindow.window
        if (w && w.devicePixelRatio > 0) return w.devicePixelRatio
        return Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1
      }
      function px(n) { return n / dpr }

      // Figures: small, at a size whose height lands on whole device pixels.
      readonly property int fontPixelSize: Math.round(Style.bar.iconSize * 6 / 12)
      TextMetrics {
        id: figures
        font.family: button.fontFamily
        font.pixelSize: glyph.fontPixelSize * 100
        font.bold: true
        text: "147"
      }
      readonly property real figureRatio: Math.max(0.3, -figures.tightBoundingRect.y / (fontPixelSize * 100))
      function figureError(size) {
        var h = size * figureRatio * dpr
        return Math.abs(h - Math.round(h))
      }
      readonly property int fontSize: {
        var best = fontPixelSize
        var err = figureError(best)
        for (var n = fontPixelSize - 1; n <= fontPixelSize + 1; n++) {
          var e = figureError(n)
          if (n > 0 && e < err - 0.02) { best = n; err = e }
        }
        return best
      }
      readonly property int digitPx: Math.max(4, Math.round(fontSize * figureRatio * dpr))
      TextMetrics {
        id: field
        font.family: button.fontFamily
        font.pixelSize: glyph.fontSize
        font.bold: true
        text: "0.0"
      }

      // All in device pixels, top to bottom: the arc, its base line, a gap,
      // the figures. The whole icon is as tall as the glyph icons beside it.
      readonly property real strokePx: Math.max(1, Math.round(1.2 * dpr))
      readonly property real heightPx: Math.round(Style.bar.iconFont * dpr)
      readonly property real gapPx: Math.max(1, Math.round(0.8 * dpr))
      readonly property real tickPx: Math.max(1, Math.round(0.8 * dpr))   // how far the tick stands out of the rim
      readonly property real dialPx: heightPx - gapPx - digitPx       // top of the tick at 1.0 to the base
      readonly property real radiusPx: dialPx - tickPx - strokePx / 2 // centre line of the arc
      readonly property real widthPx: Math.max(2 * dialPx, Math.ceil(field.advanceWidth * dpr))
      readonly property real cxPx: widthPx / 2
      readonly property real cyPx: dialPx
      // Needle: wide at the hub, tapering to a point at the inside of the rim.
      readonly property real needlePx: radiusPx - strokePx / 2
      readonly property real needleHalfPx: Math.max(1.5, Math.round(1.4 * dpr))

      property real gridX: 0
      property real gridY: 0
      readonly property real baseX: Math.round((button.width - width) / 2)
      readonly property real baseY: Math.round((button.height - height) / 2)
      function resnap() {
        var w = QsWindow.window
        if (!w || !w.contentItem) return
        var p = button.mapToItem(w.contentItem, baseX, baseY)
        var nx = (Math.round(p.x * dpr) - p.x * dpr) / dpr
        var ny = (Math.round(p.y * dpr) - p.y * dpr) / dpr
        if (Math.abs(nx - gridX) > 0.001) gridX = nx
        if (Math.abs(ny - gridY) > 0.001) gridY = ny
      }
      property var watched: []
      function unwatch() {
        for (var i = 0; i < watched.length; i++) {
          var o = watched[i]
          if (!o) continue
          o.xChanged.disconnect(glyph.resnap)
          o.yChanged.disconnect(glyph.resnap)
        }
        watched = []
      }
      function watchAncestors() {
        unwatch()
        var list = []
        for (var it = button; it; it = it.parent) {
          it.xChanged.connect(glyph.resnap)
          it.yChanged.connect(glyph.resnap)
          list.push(it)
        }
        watched = list
        resnap()
      }
      Component.onCompleted: Qt.callLater(watchAncestors)
      Component.onDestruction: unwatch()
      onDprChanged: resnap()
      onBaseXChanged: resnap()
      onBaseYChanged: resnap()

      width: px(widthPx)
      height: px(heightPx)
      x: baseX + gridX
      y: baseY + gridY
      scale: button.pressScale

      // Needle direction: unit vector from the centre of the base.
      readonly property real rad: root.angle * Math.PI / 180
      readonly property real ux: Math.sin(rad)
      readonly property real uy: -Math.cos(rad)

      Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        antialiasing: true

        ShapePath {   // the half circle
          strokeColor: glyph.ink
          strokeWidth: glyph.px(glyph.strokePx)
          fillColor: "transparent"
          capStyle: ShapePath.FlatCap
          PathAngleArc {
            centerX: glyph.px(glyph.cxPx)
            centerY: glyph.px(glyph.cyPx)
            radiusX: glyph.px(glyph.radiusPx)
            radiusY: glyph.px(glyph.radiusPx)
            startAngle: 180
            sweepAngle: 180
          }
        }

        ShapePath {   // the needle: a slim triangle from the centre to near the rim
          strokeColor: "transparent"
          strokeWidth: 0
          fillColor: root.needleColor
          startX: glyph.px(glyph.cxPx + glyph.needlePx * glyph.ux)
          startY: glyph.px(glyph.cyPx + glyph.needlePx * glyph.uy)
          PathLine {
            x: glyph.px(glyph.cxPx - glyph.needleHalfPx * glyph.uy)
            y: glyph.px(glyph.cyPx + glyph.needleHalfPx * glyph.ux)
          }
          PathLine {
            x: glyph.px(glyph.cxPx + glyph.needleHalfPx * glyph.uy)
            y: glyph.px(glyph.cyPx - glyph.needleHalfPx * glyph.ux)
          }
          PathLine {
            x: glyph.px(glyph.cxPx + glyph.needlePx * glyph.ux)
            y: glyph.px(glyph.cyPx + glyph.needlePx * glyph.uy)
          }
        }

        ShapePath {   // the tick: across the rim where the needle points, a little proud of it
          strokeColor: "#ffffff"
          strokeWidth: glyph.px(Math.max(1, Math.round(1.2 * glyph.dpr)))
          fillColor: "transparent"
          capStyle: ShapePath.FlatCap
          startX: glyph.px(glyph.cxPx + glyph.needlePx * glyph.ux)
          startY: glyph.px(glyph.cyPx + glyph.needlePx * glyph.uy)
          PathLine {
            x: glyph.px(glyph.cxPx + (glyph.radiusPx + glyph.strokePx / 2 + glyph.tickPx) * glyph.ux)
            y: glyph.px(glyph.cyPx + (glyph.radiusPx + glyph.strokePx / 2 + glyph.tickPx) * glyph.uy)
          }
        }

        ShapePath {   // the hub the needle turns on
          strokeColor: "transparent"
          strokeWidth: 0
          fillColor: root.needleColor
          PathAngleArc {
            centerX: glyph.px(glyph.cxPx)
            centerY: glyph.px(glyph.cyPx)
            radiusX: glyph.px(glyph.needleHalfPx)
            radiusY: glyph.px(glyph.needleHalfPx)
            startAngle: 180
            sweepAngle: 180
          }
        }
      }

      // Centred in a fixed three-character field, under the dial.
      Text {
        id: numberText
        textFormat: Text.PlainText
        renderType: Text.NativeRendering
        text: root.shown
        color: glyph.ink
        font.family: button.fontFamily
        font.pixelSize: glyph.fontSize
        font.bold: true
        width: field.advanceWidth
        horizontalAlignment: Text.AlignHCenter
        x: glyph.px(Math.round((glyph.widthPx - field.advanceWidth * glyph.dpr) / 2))
        y: glyph.px(glyph.heightPx) - baselineOffset
      }
    }
  }

  // WidgetButton has no wheel handler: scroll up for the next slower
  // increment, down for the next quicker one.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.NoButton
    onWheel: function(wheel) {
      var d = wheel.angleDelta.y !== 0 ? wheel.angleDelta.y : -wheel.angleDelta.x
      if (d !== 0) root.nudge(d > 0 ? 1 : -1)
    }
  }

  // ---------- Panel: a slider over the rates, anchored under the icon ----------
  // The stock anchored popup (KeyboardPanel) with the stock slider: drag,
  // click the track or scroll over it; the minus and plus buttons move one
  // increment, as do the arrow keys and h/l. Esc or a click outside closes.
  // Increments: 0.05 up to 1, then 0.5 up to 10 on the slider; 10 to 60 in
  // tens as buttons under it. Scrolling over the bar icon walks the same list.
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(300))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.close()
      onActivateRequested: root.close()
      onMoveRequested: function(dx, dy) { root.nudge(dx !== 0 ? dx : -dy) }

      Column {
        id: column
        width: parent.width
        spacing: Style.spacing.md

        Item {
          width: parent.width
          implicitHeight: Math.max(title.implicitHeight, reading.implicitHeight)
          PanelSectionHeader {
            id: title
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: "POLL RATE"
            foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
            fontFamily: button.fontFamily
          }
          Text {
            id: reading
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: root.fmt(root.value) + " s"
            color: root.bar ? root.bar.foreground : Commons.Color.foreground
            font.family: button.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
          }
        }

        Item {
          width: parent.width
          implicitHeight: Math.max(minus.implicitHeight, slider.implicitHeight)

          Button {
            id: minus
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: "\u2212"
            bordered: true
            tooltipText: "One increment quicker"
            fontFamily: button.fontFamily
            foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
            onClicked: root.nudge(-1)
          }
          PanelSlider {
            id: slider
            bar: root.bar
            anchors.left: minus.right
            anchors.right: plus.left
            anchors.leftMargin: Style.spacing.md
            anchors.rightMargin: Style.spacing.md
            anchors.verticalCenter: parent.verticalCenter
            minimum: 0
            maximum: root.sliderMax
            step: 1
            integer: true
            value: Math.min(root.index, root.sliderMax)
            onMoved: function(v) { root.setIndex(v) }
          }
          Button {
            id: plus
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: "+"
            bordered: true
            tooltipText: "One increment slower"
            fontFamily: button.fontFamily
            foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
            onClicked: root.nudge(1)
          }
        }

        Row {
          anchors.right: parent.right
          spacing: Style.spacing.md
          Repeater {
            model: root.tens
            delegate: Button {
              required property var modelData
              text: root.fmt(modelData)
              bordered: true
              selected: String(modelData) === root.value
              fontFamily: button.fontFamily
              foreground: root.bar ? root.bar.foreground : Commons.Color.foreground
              onClicked: root.setIndex(root.steps.indexOf(modelData))
            }
          }
        }
      }
    }
  }
}
