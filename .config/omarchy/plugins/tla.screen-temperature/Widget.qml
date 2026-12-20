import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Port of the waybar custom/screen-temperature module for the omarchy 4 shell
// bar. Reads hyprsunset's current temperature, draws it as a battery-style
// body with "<T>K" inside, tinted on a warm/cool gradient, and drives the
// same ~/.config/waybar/cycle-temperature.sh
// helper the keybinds and old bar used (single source of stepping/wrap logic).
//   scroll up/right = +10K, down/left = -10K    left click = -500K    right click = +500K    middle click = display off
BarWidget {
  id: root
  moduleName: "tla.screen-temperature"

  property int temp: 0
  readonly property bool has: temp > 0

  // Warm/cool tint, ported verbatim from the waybar awk gradient: deviation
  // from 5000K, sqrt-shaped so the first steps shift color hard then taper.
  function tint(t) {
    t = Math.max(0, Math.min(10000, t))
    var d = (t - 5000) / 5000
    var r, g, b
    if (d < 0) { var s = Math.sqrt(-d); r = 255; g = Math.round(255 - s * 120); b = Math.round(255 - s * 150) }
    else       { var s2 = Math.sqrt(d); r = Math.round(255 - s2 * 150); g = Math.round(255 - s2 * 120); b = 255 }
    r = Math.max(100, r); g = Math.max(100, g); b = Math.max(100, b)
    function h(n) { return ("0" + n.toString(16)).slice(-2) }
    return "#" + h(r) + h(g) + h(b)
  }

  function refresh() { if (!tempProc.running) tempProc.running = true }
  // Same stepping/wrap math as cycle-temperature.sh, so the label can move
  // the instant you click or scroll instead of waiting for the next poll.
  function nextTemp(t, step) {
    var abs = Math.abs(step), next
    if (abs >= 500) {
      next = step < 0 ? Math.floor((t - 1) / abs) * abs : Math.floor((t + abs) / abs) * abs
      if (next === t) next = t + step
    } else next = t + step
    if (next < 1000) next = 10000
    else if (next > 10000) next = 1000
    return next
  }

  property double holdUntil: 0
  function cycle(step) {
    if (root.has) root.temp = nextTemp(root.temp, step)
    root.holdUntil = Date.now() + 800
    if (root.bar) root.bar.run("\"$HOME/.config/waybar/cycle-temperature.sh\" " + step)
  }

  visible: has
  implicitWidth: has ? button.implicitWidth : 0
  implicitHeight: button.implicitHeight

  IpcHandler {
    target: "tla.screen-temperature"
    function refresh(): void { root.broadcast("refresh") }
  }

  Process {
    id: tempProc
    command: ["hyprctl", "hyprsunset", "temperature"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (Date.now() < root.holdUntil) return
        var t = parseInt(String(text).trim(), 10)
        root.temp = isNaN(t) ? 0 : t
      }
    }
  }

  Timer {
    interval: 2000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // ---------- Bar icon: plain bar, full value inside ----------
  // tla.battery's glyph body without the nub, made wide enough for "6000K" at
  // the battery's number size: same font pick, digit height, margin, pad,
  // stroke and notched corners; the number drawn twice (icon colour over the empty part, bar
  // background over the fill).
  readonly property int minTemp: 1000     // cycle-temperature.sh wrap range
  readonly property int maxTemp: 10000
  // The fill snaps to 500K steps; the number stays the real value.
  readonly property real steppedFraction: {
    var t = Math.max(minTemp, Math.min(maxTemp, Math.round(temp / 500) * 500))
    return (t - minTemp) / (maxTemp - minTemp)
  }
  readonly property color iconColor: root.tint(root.temp)
  readonly property color iconCutColor: root.bar ? root.bar.background : Commons.Color.background

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    labelVisible: false
    hasVisualContent: true
    foreground: root.iconColor
    fontSize: Style.bar.iconFont
    fixedWidth: vertical ? -1 : Math.round(glyph.width + Style.bar.iconSlot - Style.bar.iconCanvas)
    fixedHeight: vertical ? Style.bar.iconSlot : -1
    tooltipText: "Screen temperature: " + root.temp + "K\nscroll ±10  ·  click ∓500  ·  middle: display off"
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.cycle(500)
      else if (mouseButton === Qt.MiddleButton) {
        if (root.bar) root.bar.run("\"$HOME/.config/waybar/screen-display-toggle.sh\"")
      } else root.cycle(-500)
    }

    Item {
      id: glyph
      // Every edge on a whole device pixel at the window's own ratio (2 or
      // 1.6 on the laptop, 1.25 on the desktop; Screen's ratio can be wrong
      // at fractional scales), and the drawing shifted onto the device grid
      // wherever it lands, as in tla.battery's BatteryGlyph.
      readonly property real dpr: {
        var w = QsWindow.window
        if (w && w.devicePixelRatio > 0) return w.devicePixelRatio
        return Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1
      }
      function px(n) { return n / dpr }

      // The battery's number size (its fontPixelSize), then BatteryGlyph's
      // pick among the sizes next to it: the one whose figure height lands
      // nearest a whole device pixel. Figure height measured at 100x.
      readonly property int fontPixelSize: Math.round(Style.bar.iconSize * 10 / 12)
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
      readonly property int digitPx: Math.max(6, Math.round(fontSize * figureRatio * dpr))
      readonly property int marginPx: Math.max(1, Math.round(digitPx / 10))
      readonly property int padPx: Math.max(1, Math.round(digitPx / 10))
      readonly property int strokePx: Math.max(2, Math.round(digitPx / 6))
      readonly property int bodyHeightPx: digitPx + 2 * (marginPx + padPx + strokePx)
      readonly property int cornerPx: Math.max(1, strokePx - 1)

      // Width from a fixed reference label, so it never moves with the value:
      // "6000K" plus the margin each side (the battery's own body is 2h wide).
      TextMetrics {
        id: reference
        font.family: button.fontFamily
        font.pixelSize: glyph.fontSize
        font.bold: true
        text: "6000K"
      }
      readonly property int innerWidthPx: Math.ceil(reference.advanceWidth * dpr) + 2 * marginPx + 2
      readonly property int bodyWidthPx: innerWidthPx + 2 * (strokePx + padPx)
      readonly property int innerHeightPx: bodyHeightPx - 2 * (strokePx + padPx)
      readonly property int fillWidthPx: Math.round(innerWidthPx * root.steppedFraction)

      // Offset that puts the drawing's top-left corner on a device pixel.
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
      // Any ancestor moving (bar neighbours resizing) can change where the
      // widget falls on the grid.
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

      width: px(bodyWidthPx)
      height: px(bodyHeightPx)
      x: baseX + gridX
      y: baseY + gridY
      scale: button.pressScale

      // The outline as four bars with the same notch at every corner.
      // Antialiasing off: every edge is on a device pixel.
      Rectangle {
        antialiasing: false
        x: glyph.px(glyph.cornerPx)
        width: glyph.px(glyph.bodyWidthPx - 2 * glyph.cornerPx)
        height: glyph.px(glyph.strokePx)
        color: root.iconColor
      }
      Rectangle {
        antialiasing: false
        x: glyph.px(glyph.cornerPx)
        y: glyph.px(glyph.bodyHeightPx - glyph.strokePx)
        width: glyph.px(glyph.bodyWidthPx - 2 * glyph.cornerPx)
        height: glyph.px(glyph.strokePx)
        color: root.iconColor
      }
      Rectangle {
        antialiasing: false
        y: glyph.px(glyph.cornerPx)
        width: glyph.px(glyph.strokePx)
        height: glyph.px(glyph.bodyHeightPx - 2 * glyph.cornerPx)
        color: root.iconColor
      }
      Rectangle {
        antialiasing: false
        x: glyph.px(glyph.bodyWidthPx - glyph.strokePx)
        y: glyph.px(glyph.cornerPx)
        width: glyph.px(glyph.strokePx)
        height: glyph.px(glyph.bodyHeightPx - 2 * glyph.cornerPx)
        color: root.iconColor
      }

      Item {
        id: inner
        x: glyph.px(glyph.strokePx + glyph.padPx)
        y: glyph.px(glyph.strokePx + glyph.padPx)
        width: glyph.px(glyph.innerWidthPx)
        height: glyph.px(glyph.innerHeightPx)

        Rectangle {
          // The fill, in 500K steps over 1000..10000K.
          antialiasing: false
          width: glyph.px(glyph.fillWidthPx)
          height: parent.height
          color: root.iconColor
        }

        // Plain width of the label, to work out how much to tighten it.
        TextMetrics {
          id: plain
          font.family: button.fontFamily
          font.pixelSize: glyph.fontSize
          font.bold: true
          text: numberText.text
        }

        // The number twice: icon colour over the empty part, bar background
        // clipped to the fill. Baseline on a whole pixel, marginPx + digitPx
        // down from the fill's top, so the figures have marginPx above and
        // below. Wider labels (10000K) tighten in whole device pixels.
        Text {
          id: numberText
          readonly property int chars: Math.max(1, text.length)
          readonly property real roomPx: glyph.innerWidthPx - 2 * glyph.marginPx
          readonly property int trackPx: Math.max(-3, Math.min(0, Math.floor((roomPx - plain.advanceWidth * glyph.dpr) / chars)))
          textFormat: Text.PlainText
          renderType: Text.NativeRendering
          text: root.temp + "K"
          color: root.iconColor
          font.family: button.fontFamily
          font.pixelSize: glyph.fontSize
          font.bold: true
          font.letterSpacing: glyph.px(trackPx)
          x: glyph.px(Math.round((glyph.innerWidthPx - (plain.advanceWidth * glyph.dpr + trackPx * chars)) / 2))
          y: glyph.px(glyph.marginPx + glyph.digitPx) - baselineOffset
        }

        Item {
          width: glyph.px(glyph.fillWidthPx)
          height: parent.height
          clip: true

          Text {
            x: numberText.x
            y: numberText.y
            textFormat: Text.PlainText
            renderType: Text.NativeRendering
            text: numberText.text
            color: root.iconCutColor
            font: numberText.font
          }
        }
      }
    }
  }

  // WidgetButton has no wheel handler; overlay one for the fine ±10 steps.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.NoButton
    // Vertical: up +10, down -10, as before. Sideways (two-finger swipe,
    // tilt wheel): right +10, left -10. Qt reports scrolling right as a
    // negative x delta, the same way scrolling down is a negative y, so the
    // two axes follow the same system scroll direction (natural scrolling,
    // if turned on, flips both alike). A diagonal swipe acts on its dominant
    // axis only. Touchpads may send pixelDelta without angleDelta.
    onWheel: function(wheel) {
      var dx = wheel.angleDelta.x !== 0 ? wheel.angleDelta.x : wheel.pixelDelta.x
      var dy = wheel.angleDelta.y !== 0 ? wheel.angleDelta.y : wheel.pixelDelta.y
      if (dx === 0 && dy === 0) return
      if (Math.abs(dx) > Math.abs(dy)) root.cycle(dx < 0 ? 10 : -10)
      else root.cycle(dy > 0 ? 10 : -10)
    }
  }
}
