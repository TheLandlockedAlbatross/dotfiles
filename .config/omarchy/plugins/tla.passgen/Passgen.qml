import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Tokens.js" as Tokens

// Passphrase popup for ~/.local/bin/passgen.
//
// Summoned by `passgen-copy` (Super+Ctrl+Slash, Passwords > Generate passphrase).
// Shows a fresh passphrase in the monospace font with word edges and separators
// marked, its bits and word count. Wheel, -/+ buttons, Up/Down and +/- set the
// word count from 1 to 50; under passgen's 100-bit floor the bits turn the
// theme's urgent colour with "weak" (the popup allows it; the CLI keeps the
// floor). Regenerate, Copy (passgen-copy --stdin: 45 s, not in clipboard
// history), Save to Bitwarden (passgen-copy --stdin --save). Esc or a click
// outside closes with nothing copied.
//
// IPC surface: `omarchy-shell shell call` can call any function on this root
// item, so the root defines only open, close and toggle. Everything else lives
// in the child QtObject `core`, which the shell cannot reach.
//
// Screen capture: ~/.config/hypr/conf.d/60-bitwarden.conf sets no_screen_share
// on layer namespace "tla-passgen". Hyprland applies it when the layer is
// mapped; OverlayWindow maps a fresh layer on every open. After each map,
// passgen-capture-check grabs the layer into memory and checks it is solid
// black; the passphrase is drawn only after it answers "safe". Otherwise the
// popup says it is hidden (Copy still works).
//
// Speed: one `passgen --serve` helper lives while the popup is open (started as
// it opens; the list is hashed and checked once). A word-count change is one
// line on its stdin and one JSON line back. Requests are coalesced: at most one
// in flight, and an answer for a count no longer wanted is dropped.
//
// Secret handling: the passphrase travels on the helper's stdout pipe and leaves
// on passgen-copy's stdin. It is never in an argv, the environment, a file or a
// log line. Closing ends the helper and drops every reference to it (the JS
// engine cannot promise to zero the old string's memory; it is unreachable and
// collected).
//
// Test hooks (IpcHandler target tla.passgen: state, wheel, spin, latency) exist
// only when the shell was started with PASSGEN_POPUP_TEST=1.
Item {
  id: root

  function open(payloadJson) { core.open() }
  function close() { core.close() }
  function toggle() { if (core.opened) core.close(); else core.open() }

  QtObject {
    id: core

    readonly property string home: Quickshell.env("HOME")
    readonly property string passgenBin: home + "/.local/bin/passgen"
    readonly property string copyBin: home + "/.local/bin/passgen-copy"
    readonly property string checkBin: home + "/.local/bin/passgen-capture-check"
    readonly property string statePath: home + "/.local/state/passgen-popup.json"
    readonly property bool testHooks: Quickshell.env("PASSGEN_POPUP_TEST") === "1"
    readonly property int minCount: 1
    readonly property int maxCount: 50

    property bool opened: false
    property int words: 5
    property real floorBits: 100
    property real bits: 0
    property real keystrokes: 0
    property bool weak: false
    property string passphrase: ""
    property var tokens: []
    property string errorText: ""
    property string handoffText: ""
    // "" closed, "pending", "safe", "exposed", "error"
    property string capture: ""
    readonly property bool showSecret: capture === "safe" && tokens.length > 0

    property bool inFlight: false
    property bool helperReady: false
    property bool wantFresh: false
    property real wheelAccum: 0

    // Timing probes (no secret content).
    property real tChange: 0
    property real tOpen: 0
    property var latencies: []
    property real lastOpenMs: -1
    property int draws: 0
    property int requestsSent: 0

    // Menu surface tokens, like the clipboard manager.
    property color background: Commons.Color.menu.background
    property color foreground: Commons.Color.menu.text
    property color border: Commons.Color.menu.border
    property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
    property color scrim: Commons.Color.menu.scrim
    property color chipBackground: Commons.Color.menu.selectedBackground
    property color altWord: Commons.Color.menu.selectedText
    property color muted: Commons.Color.muted
    property color weakColor: Commons.Color.urgent
    readonly property int cornerRadius: Style.cornerRadius
    property string fontFamily: Style.font.menuFamily

    function open() {
      core.tOpen = Date.now()
      core.capture = "pending"
      core.opened = true
      core.errorText = ""
      core.startHelper()
      core.request(true)
    }

    function close() {
      core.opened = false
      core.capture = ""
      if (checkProc.running) checkProc.running = false
      core.stopHelper()
      core.passphrase = ""
      core.tokens = []
    }

    // Called once the fresh layer is mapped and revealed.
    function startCheck() {
      if (!core.opened || checkProc.running) return
      core.capture = "pending"
      checkProc.running = true
    }

    function checkDone(code) {
      if (!core.opened) return
      core.capture = code === 0 ? "safe" : (code === 1 ? "exposed" : "error")
      core.armProbe()
    }

    function startHelper() {
      if (helper.running) return
      core.inFlight = false
      core.helperReady = false
      helper.stdinEnabled = true
      helper.running = true
    }

    function stopHelper() {
      core.inFlight = false
      core.helperReady = false
      if (!helper.running) return
      helper.stdinEnabled = false     // EOF: the helper exits on its own
      stopTimer.restart()             // and is terminated if it has not
    }

    // Ask for the current count; fresh = a new draw even for the same count.
    // With a request in flight only the wish is recorded.
    function request(fresh) {
      if (fresh) core.wantFresh = true
      if (!core.helperReady || core.inFlight) return
      core.inFlight = true
      core.wantFresh = false
      core.requestsSent += 1
      helper.write(String(core.words) + "\n")
    }

    function handleAnswer(line) {
      core.inFlight = false
      var a = null
      try { a = JSON.parse(line) } catch (e) { a = null }
      if (!a || a.error) {
        core.errorText = strings.t("error").arg(a && a.error ? a.error : "bad answer")
        return
      }
      if (!core.opened) return
      if (a.words !== core.words || core.wantFresh) { a = null; core.request(false); return }
      core.errorText = ""
      core.bits = Number(a.bits) || 0
      core.keystrokes = Number(a.mean_keystrokes) || 0
      core.floorBits = Number(a.min_bits) || 100
      core.weak = !!a.weak
      core.passphrase = String(a.passphrase || "")
      core.tokens = Tokens.build(core.passphrase, a.lengths || [])
      core.draws += 1
      a = null
      core.armProbe()
    }

    function armProbe() {
      if (!core.showSecret) return
      frameProbe.armed = true
      frameProbe.running = true
    }

    function setWords(n) {
      var next = Math.max(core.minCount, Math.min(core.maxCount, n))
      if (next === core.words) return
      core.tChange = Date.now()
      core.words = next
      saveTimer.restart()
      core.request(false)
    }

    function regenerate() {
      core.tChange = Date.now()
      core.request(true)
    }

    // One notch = 120 units of angleDelta; touchpads send smaller steps that add up.
    function wheel(deltaY) {
      core.wheelAccum += deltaY
      var steps = Math.trunc(core.wheelAccum / 120)
      if (steps === 0) return
      core.wheelAccum -= steps * 120
      core.setWords(core.words + steps)
    }

    function copy(save) {
      if (!core.passphrase || copyProc.running) return
      core.handoffText = core.passphrase
      copyProc.command = save ? [core.copyBin, "--stdin", "--save"] : [core.copyBin, "--stdin"]
      copyProc.stdinEnabled = true
      copyProc.running = true
      core.close()
    }
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  Process {
    id: helper
    command: [core.passgenBin, "--serve"]
    stdout: SplitParser { onRead: function(line) { core.handleAnswer(line) } }
    stderr: StdioCollector { waitForEnd: true }
    onStarted: {
      core.helperReady = true
      if (core.opened) core.request(false)
    }
    onExited: function(code, status) {
      core.helperReady = false
      core.inFlight = false
      if (core.opened && code !== 0) core.errorText = strings.t("error").arg("exit " + code)
    }
  }

  Process {
    id: checkProc
    command: [core.checkBin]
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(code, status) { core.checkDone(code) }
  }

  Timer {
    id: stopTimer
    interval: 1500
    onTriggered: if (helper.running && !core.opened) helper.running = false
  }

  Timer {
    id: saveTimer
    interval: 400
    onTriggered: stateFile.setText(JSON.stringify({ words: core.words }) + "\n")
  }

  // First frame with the passphrase on screen: change -> frame, and open -> frame.
  FrameAnimation {
    id: frameProbe
    property bool armed: false
    running: false
    onTriggered: {
      running = false
      if (!armed) return
      armed = false
      var now = Date.now()
      if (core.tOpen > 0) { core.lastOpenMs = now - core.tOpen; core.tOpen = 0; return }
      if (core.tChange > 0) {
        var l = core.latencies.slice(-199)
        l.push(now - core.tChange)
        core.latencies = l
        core.tChange = 0
      }
    }
  }

  Process {
    id: copyProc
    onStarted: {
      copyProc.write(core.handoffText + "\n")
      core.handoffText = ""
      copyProc.stdinEnabled = false
    }
    onExited: core.handoffText = ""
  }

  FileView {
    id: stateFile
    path: core.statePath
    printErrors: false
    onLoaded: {
      try {
        var w = Number(JSON.parse(text()).words)
        if (w >= core.minCount && w <= core.maxCount) core.words = Math.round(w)
      } catch (e) {}
    }
  }

  // Test and timing hooks: only with PASSGEN_POPUP_TEST=1 in the shell's
  // environment. Nothing here returns the passphrase or its length.
  IpcHandler {
    target: "tla.passgen"
    enabled: core.testHooks
    function state(): string {
      return JSON.stringify({ opened: core.opened, words: core.words, bits: core.bits, weak: core.weak,
                              shown: core.showSecret, capture: core.capture, helper: helper.running,
                              openMs: core.lastOpenMs, draws: core.draws, requests: core.requestsSent })
    }
    function wheel(n: int): string { core.wheel(n * 120); return String(core.words) }
    function spin(n: int): string {
      var step = n < 0 ? -120 : 120
      for (var i = 0; i < Math.abs(n); i++) core.wheel(step)
      return String(core.words)
    }
    function latency(): string {
      var l = core.latencies.slice().sort(function(a, b) { return a - b })
      if (!l.length) return "{}"
      return JSON.stringify({ n: l.length, median: l[Math.floor(l.length / 2)],
                              p95: l[Math.min(l.length - 1, Math.floor(l.length * 0.95))], max: l[l.length - 1] })
    }
    function resetLatency(): string { core.latencies = []; return "ok" }
  }

  // ------------------------------------------------------------ surface
  OverlayWindow {
    id: panel
    shown: core.opened
    WlrLayershell.namespace: "tla-passgen"

    onContentRevealedChanged: if (contentRevealed) {
      core.startCheck()
      keyCatcher.forceActiveFocus()
    }

    readonly property int cardWidth: Math.min(Style.space(760), panel.width - Style.gapsOut * 2)
    readonly property int cardMaxHeight: Math.max(Style.space(240), Math.round(panel.height * 0.8))

    Rectangle { anchors.fill: parent; color: core.scrim }

    MouseArea {
      anchors.fill: parent
      onClicked: core.close()
    }

    BorderSurface {
      id: card
      readonly property int pad: Style.spacing.panelPadding
      width: panel.cardWidth
      height: Math.min(panel.cardMaxHeight, header.height + passArea.wanted + footer.height + Style.spacing.panelGap * 2 + pad * 2)
      radius: core.cornerRadius
      anchors.centerIn: parent
      color: core.background
      borderSpec: core.borderSpec
      padding: pad

      MouseArea {
        anchors.fill: parent
        onClicked: {}
        onWheel: function(event) { core.wheel(event.angleDelta.y) }
      }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true
        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          var k = event.key
          if (k === Qt.Key_Escape) core.close()
          else if (k === Qt.Key_Return || k === Qt.Key_Enter) core.copy(false)
          else if (k === Qt.Key_R) core.regenerate()
          else if (k === Qt.Key_Up || k === Qt.Key_Plus || k === Qt.Key_Equal) core.setWords(core.words + 1)
          else if (k === Qt.Key_Down || k === Qt.Key_Minus || k === Qt.Key_Underscore) core.setWords(core.words - 1)
          else return
          event.accepted = true
        }
      }

      Text {
        id: header
        x: card.pad
        y: card.pad
        textFormat: Text.PlainText
        text: strings.t("title")
        color: core.foreground
        font.family: core.fontFamily
        font.pixelSize: Style.font.heading
        font.bold: true
      }

      // The passphrase: monospace, words alternating in two colours, each
      // separator in its own chip, a thin gap where the separator is "none".
      // Scrolls inside when it is taller than the space left by the controls.
      Rectangle {
        id: passArea
        readonly property int inner: Style.spacing.xxl
        readonly property int wanted: Math.max(core.showSecret ? flow.implicitHeight : 0, Style.font.display) + inner * 2
        x: card.pad
        y: header.y + header.height + Style.spacing.panelGap
        width: card.width - card.pad * 2
        height: Math.max(Style.font.display + inner * 2,
                         card.height - card.pad * 2 - header.height - footer.height - Style.spacing.panelGap * 2)
        radius: core.cornerRadius
        color: core.chipBackground
        clip: true

        Flickable {
          id: scroller
          anchors.fill: parent
          anchors.margins: passArea.inner
          contentWidth: width
          contentHeight: flow.implicitHeight
          boundsBehavior: Flickable.StopAtBounds
          interactive: core.showSecret && contentHeight > height
          clip: true

          Flow {
            id: flow
            width: scroller.width
            spacing: 0
            visible: core.showSecret

            Repeater {
              model: core.showSecret ? core.tokens : []
              delegate: Item {
                required property var modelData
                width: modelData.kind === "none" ? Style.space(3) : label.implicitWidth + (modelData.kind === "sep" ? Style.spacing.sm * 2 : 0)
                height: label.implicitHeight

                Rectangle {
                  visible: modelData.kind === "sep"
                  anchors.fill: parent
                  anchors.topMargin: Style.spacing.xxs
                  anchors.bottomMargin: Style.spacing.xxs
                  radius: Style.spacing.sm
                  color: core.border
                  opacity: 0.35
                }

                Text {
                  id: label
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: modelData.kind === "none" ? "" : modelData.text
                  font.family: Style.font.family
                  font.pixelSize: Style.font.display
                  font.bold: modelData.kind === "sep"
                  color: modelData.kind === "sep" ? core.foreground
                       : (modelData.index % 2 === 0 ? core.foreground : core.altWord)
                }
              }
            }
          }
        }

        Text {
          anchors.centerIn: parent
          width: parent.width - passArea.inner * 2
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.WordWrap
          visible: !core.showSecret
          textFormat: Text.PlainText
          text: core.capture === "exposed" ? strings.t("exposed")
              : core.capture === "error" ? strings.t("checkError")
              : core.errorText ? core.errorText
              : core.capture === "pending" ? strings.t("checking")
              : strings.t("generating")
          color: (core.capture === "exposed" || core.capture === "error" || core.errorText) ? core.weakColor : core.muted
          font.family: core.fontFamily
          font.pixelSize: Style.font.title
        }
      }

      // Stats, controls, warning and hints: pinned to the bottom of the card so
      // a long passphrase can never push them off screen.
      Column {
        id: footer
        x: card.pad
        anchors.bottom: parent.bottom
        anchors.bottomMargin: card.pad
        width: card.width - card.pad * 2
        spacing: Style.spacing.panelGap

        Row {
          spacing: Style.spacing.md
          Text {
            textFormat: Text.PlainText
            text: strings.t("stats").arg(Commons.I18n.formatNumber(core.bits, 1)).arg(core.words).arg(Math.round(core.keystrokes))
            color: core.weak ? core.weakColor : core.foreground
            font.family: core.fontFamily
            font.pixelSize: Style.font.body
          }
          Text {
            visible: core.weak
            textFormat: Text.PlainText
            text: strings.t("weak").arg(Commons.I18n.formatNumber(core.floorBits, 0))
            color: core.weakColor
            font.family: core.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
          }
        }

        Row {
          spacing: Style.spacing.controlGap

          Button {
            text: "−"
            bordered: true
            fontFamily: core.fontFamily
            tooltipText: strings.t("fewer")
            enabled: core.words > core.minCount
            opacity: enabled ? 1 : 0.35
            onClicked: core.setWords(core.words - 1)
          }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(70)
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: strings.tn("words", core.words).arg(core.words)
            color: core.foreground
            font.family: core.fontFamily
            font.pixelSize: Style.font.body
          }
          Button {
            text: "+"
            bordered: true
            fontFamily: core.fontFamily
            tooltipText: strings.t("more")
            enabled: core.words < core.maxCount
            opacity: enabled ? 1 : 0.35
            onClicked: core.setWords(core.words + 1)
          }
          Item { width: Style.spacing.lg; height: 1 }
          Button {
            text: strings.t("regenerate")
            bordered: true
            fontFamily: core.fontFamily
            onClicked: core.regenerate()
          }
          Button {
            text: strings.t("save")
            bordered: true
            fontFamily: core.fontFamily
            enabled: core.passphrase !== ""
            opacity: enabled ? 1 : 0.35
            onClicked: core.copy(true)
          }
          Button {
            text: strings.t("copy")
            bordered: true
            selected: true
            fontFamily: core.fontFamily
            enabled: core.passphrase !== ""
            opacity: enabled ? 1 : 0.35
            onClicked: core.copy(false)
          }
        }

        Text {
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: strings.t("warning")
          color: core.foreground
          font.family: core.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        Text {
          textFormat: Text.PlainText
          text: strings.t("hints")
          color: core.muted
          font.family: core.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
