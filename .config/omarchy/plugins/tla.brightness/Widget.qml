import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Port of the waybar custom/screen-brightness module (Omarchy 3) for
// the omarchy 4 shell bar. Each bar's copy shows and drives only the display
// that bar is on, through ~/.config/waybar/brightness-lib.sh (backlight for the
// internal panel, DDC/CI for the rest, resolved per display at use time).
//   scroll up/down = ±1    left = -10    right = +10    middle = display off
BarWidget {
  id: root
  moduleName: "tla.brightness"

  // The output this bar copy lives on. Window screen first, then the bar's slot
  // lookup (QsWindow.window can be null on 4.0.6). Unlike tla.workspaces there
  // is no fall back to the focused monitor: that made the copy on one display
  // drive whichever display had focus. Unresolved means disabled until a later
  // poll resolves it (resolveTick re-runs the lookup), except with a single
  // screen, where there is nothing to confuse.
  property int resolveTick: 0
  readonly property string screenName: {
    root.resolveTick
    var w = QsWindow.window
    if (w && w.screen && w.screen.name) return String(w.screen.name)
    if (root.bar && root.bar.slotScreenName && root.parent) {
      var n = root.bar.slotScreenName(root.parent)
      if (n) return String(n)
    }
    var s = Quickshell.screens
    if (s && s.length === 1 && s[0] && s[0].name) return String(s[0].name)
    return ""
  }
  onScreenNameChanged: { root.resetState(); refresh() }

  // "backlight", "ddc", "none" (display without brightness control), "gone"
  // (display unplugged) or "" (not read yet / screen unknown).
  property string kind: ""
  property string label: ""
  property string tip: ""
  property int value: -1
  property int max: 100
  readonly property bool controllable: screenName !== "" && (kind === "backlight" || kind === "ddc")
  readonly property bool has: label !== ""

  function resetState() {
    root.holdUntil = 0
    root.pendingStep = 0
    root.pendingClick = 0
  }

  // Shell-quoted env prefix naming this bar's display for every script.
  function envFor(name) {
    return "WAYBAR_OUTPUT_NAME='" + String(name).replace(/'/g, "") + "' "
  }
  function script(name) { return "\"$HOME/.config/waybar/" + name + "\"" }

  function refresh() {
    if (root.screenName === "") {
      root.resolveTick++
      if (root.screenName === "") {
        root.kind = ""
        root.label = "󰃠 ?"
        root.tip = "Brightness: this bar's display is not known yet"
        return
      }
    }
    if (!readProc.running) {
      readProc.command = ["bash", "-c", root.envFor(root.screenName) + root.script("screen-brightness.sh")]
      readProc.running = true
    }
  }

  // Move the shown percentage (and its tier icon) at once, then let the helper
  // do the real change; polls are ignored while changes are pending or briefly
  // after, so a stale read can't snap the number back.
  property double holdUntil: 0
  // Same three tiers as brightness_icon in brightness-lib.sh.
  function iconFor(v) { return v < 34 ? "󰃞" : (v < 67 ? "󰃟" : "󰃠") }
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
    root.holdUntil = Date.now() + 1200
  }

  // Changes go out one helper run at a time. Input that arrives while one runs
  // is summed and sent as a single step when it finishes, so fast scrolling on
  // a slow DDC display never builds a backlog and the last input wins.
  property int pendingStep: 0
  property int pendingClick: 0
  property string writeTarget: ""
  function change(delta, click) {
    if (!root.controllable) return
    root.bump(delta)
    if (click) root.pendingClick += delta
    else root.pendingStep += delta
    root.flush()
  }
  function flush() {
    if (writeProc.running) return
    // Never carry input for one display over to another.
    if (root.writeTarget !== "" && root.writeTarget !== root.screenName) root.resetState()
    var cmd = ""
    if (root.pendingClick !== 0) {
      cmd = root.script("cycle-brightness.sh") + " " + root.pendingClick
      root.pendingClick = 0
    } else if (root.pendingStep !== 0) {
      cmd = root.script("step-brightness.sh") + " " + (root.pendingStep > 0 ? "+" : "") + root.pendingStep
      root.pendingStep = 0
    }
    if (cmd === "" || root.screenName === "") return
    root.writeTarget = root.screenName
    writeProc.command = ["bash", "-c", root.envFor(root.screenName) + cmd]
    writeProc.running = true
  }

  visible: has
  implicitWidth: has ? button.implicitWidth : 0
  implicitHeight: button.implicitHeight
  opacity: controllable || kind === "" ? 1 : 0.45

  IpcHandler {
    target: "tla.brightness"
    function refresh(): void { root.broadcast("refresh") }
  }

  Process {
    id: writeProc
    onRunningChanged: {
      if (running) return
      root.holdUntil = Date.now() + 600
      if (root.pendingClick !== 0 || root.pendingStep !== 0) root.flush()
      else refreshSoon.restart()
    }
  }

  Process {
    id: readProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (writeProc.running || Date.now() < root.holdUntil) return
        try {
          var data = JSON.parse(text)
          // A read that raced a screen change belongs to the old display.
          if (data.mon && String(data.mon) !== root.screenName) return
          root.kind = String(data.kind || "")
          root.label = String(data.text || "").replace(/<[^>]*>/g, "")
          root.tip = String(data.tooltip || "")
          root.max = data.max > 0 ? data.max : 100
          root.value = data.value >= 0 ? data.value : -1
        } catch (e) {}
      }
    }
  }

  // The old module polled every second; keep that so key presses show up.
  // Reads are cheap: the backlight is a file read, DDC values are cached.
  Timer {
    interval: 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    id: refreshSoon
    interval: 700
    onTriggered: root.refresh()
  }

  // Hotplug, lid and DPMS changes: drop held state and read again at once
  // (after a short settle so ddcutil sees the new bus).
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var n = event ? String(event.name || "") : ""
      if (n === "monitoradded" || n === "monitoraddedv2" || n === "monitorremoved"
          || n === "monitorremovedv2" || n === "configreloaded") {
        root.resolveTick++
        root.resetState()
        hotplugSettle.restart()
      }
    }
  }
  Connections {
    target: Quickshell
    function onScreensChanged() { root.resolveTick++; hotplugSettle.restart() }
  }
  Timer {
    id: hotplugSettle
    interval: 1500
    onTriggered: root.refresh()
  }

  // ---------- Bar icon: sideways bulb, number inside ----------
  // The number comes from the label, so bump() moves it at once and the moon
  // (gamma dim) and "--"/"?" states keep showing what the script says.
  readonly property var labelMatch: root.label.match(/^(\S+)\s+(\d+)%\s*$/)
  readonly property bool moon: labelMatch !== null && /^\udb81\udd94$/.test(labelMatch[1])
  readonly property int shownPercent: labelMatch ? Math.max(0, Math.min(100, parseInt(labelMatch[2], 10))) : -1
  readonly property string shownText: {
    if (root.shownPercent >= 0) return Commons.I18n.formatNumber(root.shownPercent)
    var m = root.label.match(/\s(\S+)\s*$/)
    return m ? m[1].replace(/%$/, "") : ""
  }
  // Fill in 1% steps of the full 0-100 range (the 98% cap is the helper's).
  readonly property real fillFraction: root.shownPercent >= 0 ? root.shownPercent / 100 : 0
  readonly property color iconColor: button.foreground
  // Text over the lit part takes the bar's background so it reads on the fill.
  readonly property color iconCutColor: root.bar ? root.bar.background : Commons.Color.background

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    labelVisible: false
    hasVisualContent: root.has
    // Same side margins as an icon slot around the bulb's width.
    fixedWidth: vertical ? -1 : Math.round(bulb.width + Style.bar.iconSlot - Style.bar.iconCanvas)
    fixedHeight: vertical ? Style.bar.iconSlot : -1
    tooltipText: root.controllable
      ? root.tip + "\nscroll ±1  ·  click -10  ·  right-click +10  ·  middle: display off"
      : root.tip
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.change(10, true)
      else if (mouseButton === Qt.MiddleButton) {
        if (root.bar && root.screenName !== "")
          root.bar.run(root.envFor(root.screenName) + root.script("screen-display-toggle.sh"))
      }
      else root.change(-10, true)
    }

    Item {
      id: bulb
      // Exactly the tla.battery footprint (BatteryGlyph: body round(h*2)
      // plus nub max(2, round(h/6.5)), same height, stroke and font), so the
      // two read as one family. The glass is a pear on its side: a round end
      // on the left, straight top and bottom where the number sits, then a
      // short shoulder into the neck; the screw base (two threads and the
      // contact) takes the place of the battery's nub and a little more.
      readonly property real bodyHeight: Math.round(Style.bar.iconSize + 1)
      readonly property real u: bodyHeight / 13
      readonly property real stroke: Math.max(1, Math.round(u))
      readonly property real pad: stroke
      readonly property real totalWidth: Math.round(bodyHeight * 2) + Math.max(2, Math.round(bodyHeight / 6.5))
      // The base is 4 units wide; its threads and gaps are whole device
      // pixels so they stay crisp at 1.25 and 1.6, and the contact takes
      // what is left.
      readonly property real baseWidth: 4 * u
      readonly property real threadGap: Math.max(1, Math.round(0.5 * u * dpr)) / dpr
      readonly property real threadWidth: Math.max(1, Math.round(1.1 * u * dpr)) / dpr
      readonly property real tipWidth: baseWidth - 2 * (threadGap + threadWidth)
      readonly property real glassWidth: totalWidth - baseWidth
      readonly property real taper: Math.round(3 * u)
      readonly property real neckHeight: Math.round(bodyHeight * 0.54)
      // The fill runs over the inside of the glass (1px clear of the outline,
      // like the battery), from the left edge of the round end to the neck.
      // Unlike the battery's 5% steps it is not rounded to device pixels: the
      // glass is only ~32 px wide at 1.6 (~25 at 1.25), so whole pixels would
      // merge neighbouring percents; the antialiased edge pixel keeps every
      // 1% visible.
      readonly property real dpr: Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1
      readonly property real fillWidth: root.fillFraction > 0
        ? stroke + pad + (glassWidth - 2 * (stroke + pad)) * root.fillFraction : 0
      // Where the straight part ends.
      readonly property real bellyEnd: glassWidth - taper

      width: totalWidth
      height: bodyHeight
      x: Math.round((button.width - width) / 2)
      y: Math.round((button.height - height) / 2)
      scale: button.pressScale

      Canvas {
        id: glassCanvas
        anchors.fill: parent
        antialiasing: true
        readonly property color ink: root.iconColor
        readonly property real fillW: bulb.fillWidth
        readonly property real fillAlpha: root.moon ? 0.45 : 1
        onInkChanged: requestPaint()
        onFillWChanged: requestPaint()
        onFillAlphaChanged: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        function glassPath(ctx, inset) {
          var h = bulb.bodyHeight, r = h / 2, cy = h / 2
          var top = inset, bot = h - inset
          var nTop = cy - bulb.neckHeight / 2 + inset, nBot = cy + bulb.neckHeight / 2 - inset
          var x1 = bulb.bellyEnd, x2 = bulb.glassWidth - inset
          ctx.beginPath()
          ctx.moveTo(r, top)
          ctx.lineTo(x1, top)
          ctx.bezierCurveTo(x1 + bulb.taper * 0.55, top, x2 - bulb.taper * 0.5, nTop, x2, nTop)
          ctx.lineTo(x2, nBot)
          ctx.bezierCurveTo(x2 - bulb.taper * 0.5, nBot, x1 + bulb.taper * 0.55, bot, x1, bot)
          ctx.lineTo(r, bot)
          ctx.arc(r, cy, r - inset, Math.PI / 2, Math.PI * 1.5, false)
          ctx.closePath()
        }

        onPaint: {
          var ctx = getContext("2d")
          ctx.reset()
          ctx.clearRect(0, 0, width, height)
          var s = bulb.stroke, h = bulb.bodyHeight, cy = h / 2
          // Lit part of the glass, clipped to its inside.
          if (fillW > 0) {
            ctx.save()
            glassPath(ctx, s + bulb.pad)
            ctx.clip()
            ctx.globalAlpha = fillAlpha
            ctx.fillStyle = ink
            ctx.fillRect(0, 0, fillW, h)
            ctx.restore()
          }
          // Glass outline.
          ctx.strokeStyle = ink
          ctx.lineWidth = s
          glassPath(ctx, s / 2)
          ctx.stroke()
          // Screw base: two threads and the contact, solid like the battery nub.
          ctx.fillStyle = ink
          var x = bulb.glassWidth, nh = bulb.neckHeight
          for (var i = 0; i < 2; i++) {
            ctx.fillRect(x + bulb.threadGap, cy - nh / 2, bulb.threadWidth, nh)
            x += bulb.threadGap + bulb.threadWidth
          }
          var th = Math.round(nh * 0.5)
          ctx.fillRect(x, cy - th / 2, bulb.tipWidth, th)
        }
      }

      // The number twice: in the icon colour over the dark glass, and in the
      // bar background clipped to the lit part.
      Item {
        id: numberBox
        x: bulb.stroke + bulb.pad
        y: 0
        width: bulb.glassWidth - 2 * (bulb.stroke + bulb.pad)
        height: bulb.bodyHeight

        Text {
          id: numberText
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: root.shownText
          color: root.iconColor
          font.family: button.fontFamily
          font.pixelSize: Math.round(bulb.bodyHeight * 10 / 13)
          font.bold: true
          // Three digits ("100") need a hair less room to clear the shoulder.
          font.letterSpacing: text.length > 2 ? -0.6 * bulb.u : 0
        }

        Item {
          width: Math.max(0, bulb.fillWidth - numberBox.x)
          height: parent.height
          clip: true
          visible: !root.moon

          Text {
            x: numberText.x
            y: numberText.y
            textFormat: Text.PlainText
            text: numberText.text
            color: root.iconCutColor
            font: numberText.font
          }
        }
      }
    }
  }

  // WidgetButton has no wheel handler; overlay one for the ±1 steps.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.NoButton
    // Vertical: up +1, down -1, as before. Sideways (two-finger swipe, tilt
    // wheel): right +1, left -1, matching tla.screen-temperature. Qt reports
    // scrolling right as a negative x delta, the same way scrolling down is a
    // negative y, so both axes follow the system scroll direction (natural
    // scrolling flips both alike). A diagonal swipe acts on its dominant axis
    // only, and an event with no part on an axis never counts as a step on
    // it. Touchpads may send pixelDelta without angleDelta.
    onWheel: function(wheel) {
      var dx = wheel.angleDelta.x !== 0 ? wheel.angleDelta.x : wheel.pixelDelta.x
      var dy = wheel.angleDelta.y !== 0 ? wheel.angleDelta.y : wheel.pixelDelta.y
      if (dx === 0 && dy === 0) return
      if (Math.abs(dx) > Math.abs(dy)) root.change(dx < 0 ? 1 : -1, false)
      else root.change(dy > 0 ? 1 : -1, false)
    }
  }
}
