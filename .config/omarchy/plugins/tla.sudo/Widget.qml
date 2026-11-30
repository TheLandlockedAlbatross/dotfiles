import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Chat sudo: which Claude Code chats hold root (~/.local/bin/chat-sudo), and an
// attached panel to give or take it.
//   bar icon     none armed: the stock closed lock in the bar colour;
//                N armed: the open lock in the urgent red with N beside it;
//                status unavailable (the CLI failed or is missing): the
//                closed lock dimmed with a "?" beside it, never "not armed"
//   click        toggle the panel under the icon (like Bluetooth or Power)
//   right click  disarm every chat at once (the panel when none is armed)
// The bar polls `chat-sudo status --json --count` (grants only, no herdr
// calls). The panel's chat list (`status --json`, names from herdr) is
// fetched when it opens and while it stays open, and its row order is frozen
// from the moment it opens so nothing moves under the pointer.
// Panel: armed chats first, then the rest. Clicking a chat, or Enter on it,
// opens its durations in place; an armed chat also offers Disarm. Arming
// closes the panel and asks through the polkit dialog, which shows the pid and
// name being armed.
// Keys: j/k or arrows move, Enter opens/picks, h/l or arrows move between the
// buttons, Delete disarms the selected chat, Esc closes.
Panel {
  id: root
  moduleName: "tla.sudo"
  ipcTarget: "tla.sudo"
  manageIpc: false

  property bool available: true
  property int count: 0
  property string tip: ""
  property var chats: []
  readonly property bool armed: available && count > 0

  // Row order while the panel is open: pid -> position, and pid -> whether it
  // sat under ARMED when the panel opened. Empty while closed.
  property var frozenOrder: ({})
  property var frozenArmed: ({})
  property bool frozen: false

  readonly property string lockClosed: ""
  readonly property string lockOpen: ""
  readonly property string cli: "\"$HOME/.local/bin/chat-sudo\""
  readonly property var durations: [
    { label: "15 min", minutes: 15 },
    { label: "1 hour", minutes: 60 },
    { label: "4 hours", minutes: 240 },
    { label: "Until exit", minutes: 0 }
  ]

  // Keyboard/hover cursor: a chat row, and within an open row one of its
  // buttons (Disarm first for an armed chat, then the durations).
  property bool cursorActive: false
  property int selectedIndex: 0
  property int expandedPid: -1
  property int buttonIndex: -1

  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Commons.Color.accent) : "transparent"
  readonly property color selectedFill: bar ? Style.selectedFillFor(bar.foreground, Commons.Color.accent) : "transparent"
  readonly property color urgentColor: bar ? bar.urgent : Commons.Color.urgent
  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(fg, 1.5)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property string countText: !available ? "?" : (count > 99 ? "99+" : String(count))
  readonly property string statusLine: !available ? "Status unavailable"
    : armed ? (count === 1 ? "1 chat armed" : count + " chats armed") : "Not armed"

  // A failing or missing CLI prints nothing on stdout, so the wrapper prints
  // the unavailable state instead; its stderr stays out of the journal.
  function statusCommand(args) {
    return ["bash", "-c", "out=$(" + root.cli + " status " + args + " 2>/dev/null) && [ -n \"$out\" ] "
      + "&& printf '%s' \"$out\" || printf '{\"available\":false}'"]
  }
  function refresh() {
    if (!countProc.running) countProc.running = true
    if (root.opened && !listProc.running) listProc.running = true
  }
  function peers() {
    return root.bar && typeof root.bar.moduleWidgets === "function" ? root.bar.moduleWidgets(root.moduleName) : [root]
  }
  function eachPeer(method) {
    var items = peers()
    for (var i = 0; i < items.length; i++)
      if (items[i] && typeof items[i][method] === "function") items[i][method]()
  }
  function run(cmd) {
    if (root.bar) root.bar.run(cmd)
    refreshSoon.restart()
  }

  function applyStatus(text, withList) {
    var data = null
    try { data = JSON.parse(text) } catch (e) { data = null }
    if (!data || data.available !== true) {
      root.available = false
      root.count = 0
      root.tip = ""
      if (withList) root.chats = []
      return
    }
    root.available = true
    root.count = Math.max(0, Number(data.count) || 0)
    root.tip = String(data.tooltip || "")
    if (withList) root.chats = arrange(Array.isArray(data.chats) ? data.chats : [])
  }

  // The first list after the panel opens sets the order; later lists keep it,
  // with chats that appeared since added at the end in the CLI's order.
  function arrange(list) {
    var i
    if (!root.frozen) {
      var order = ({}), armedAt = ({})
      for (i = 0; i < list.length; i++) {
        order[list[i].pid] = i
        armedAt[list[i].pid] = list[i].armed === true
      }
      root.frozenOrder = order
      root.frozenArmed = armedAt
      root.frozen = root.opened
    }
    var rows = list.map(function(c, n) {
      var known = root.frozenOrder[c.pid] !== undefined
      return Object.assign({}, c, {
        section: known ? root.frozenArmed[c.pid] : c.armed === true,
        rank: known ? root.frozenOrder[c.pid] : 100000 + n
      })
    })
    rows.sort(function(x, y) { return x.rank - y.rank })
    if (root.selectedIndex >= rows.length) root.selectedIndex = Math.max(0, rows.length - 1)
    return rows
  }

  function rowButtons(chat) {
    var out = chat && chat.armed ? [{ label: "Disarm", minutes: -1 }] : []
    return out.concat(durations)
  }
  function chatAt(i) { return i >= 0 && i < chats.length ? chats[i] : null }
  function subtitle(chat) {
    var bits = []
    if (chat.armed) bits.push(chat.left === "∞" ? "armed until it exits" : "armed, " + chat.left + " left")
    if (chat.status) bits.push(chat.status)
    if (chat.fleet) bits.push("fleet")
    if (chat.cwd) bits.push(chat.cwd)
    bits.push("pid " + chat.pid)
    return bits.join(" · ")
  }

  function arm(chat, minutes) {
    if (!chat) return
    root.close()
    root.run(root.cli + " arm " + minutes + " --pid " + chat.pid)
  }
  function disarm(chat) {
    root.run(root.cli + " disarm" + (chat ? " " + chat.pid : ""))
    root.expandedPid = -1
    root.buttonIndex = -1
  }
  function pressButton(chat, b) {
    if (!chat || !b) return
    if (b.minutes < 0) root.disarm(chat)
    else root.arm(chat, b.minutes)
  }
  function toggleRow(i) {
    var chat = chatAt(i)
    if (!chat) return
    root.cursorActive = true
    root.selectedIndex = i
    if (root.expandedPid === chat.pid) { root.expandedPid = -1; root.buttonIndex = -1 }
    else { root.expandedPid = chat.pid; root.buttonIndex = 0 }
  }
  function moveRow(dy) {
    if (chats.length === 0) return
    root.selectedIndex = Math.max(0, Math.min(chats.length - 1, root.selectedIndex + dy))
    root.expandedPid = -1
    root.buttonIndex = -1
  }
  function moveButton(dx) {
    var chat = chatAt(root.selectedIndex)
    if (!chat) return
    if (root.expandedPid !== chat.pid) { if (dx > 0) toggleRow(root.selectedIndex); return }
    var n = rowButtons(chat).length
    root.buttonIndex = Math.max(0, Math.min(n - 1, root.buttonIndex + dx))
  }
  function activate() {
    var chat = chatAt(root.selectedIndex)
    if (!chat) return
    if (root.expandedPid === chat.pid && root.buttonIndex >= 0) pressButton(chat, rowButtons(chat)[root.buttonIndex])
    else toggleRow(root.selectedIndex)
  }

  onOpenedChanged: {
    root.frozen = false
    if (opened) {
      cursorActive = false
      selectedIndex = 0
      expandedPid = -1
      buttonIndex = -1
      refresh()
    }
  }

  implicitWidth: button.implicitWidth + (countLabel.visible ? countLabel.implicitWidth + Style.spaceReal(2) : 0)
  implicitHeight: button.implicitHeight

  IpcHandler {
    target: "tla.sudo"
    function refresh(): void { root.eachPeer("refresh") }
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
  }

  Process {
    id: countProc
    command: root.statusCommand("--json --count")
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyStatus(text, false)
    }
  }

  Process {
    id: listProc
    command: root.statusCommand("--json")
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyStatus(text, true)
    }
  }

  // Grants also end on their own (expiry, the chat exiting), so keep polling
  // the count; the chat list only while the panel is open.
  Timer {
    interval: 2000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!countProc.running) countProc.running = true
  }

  Timer {
    interval: 3000
    running: root.opened
    repeat: true
    onTriggered: if (!listProc.running) listProc.running = true
  }

  Timer {
    id: refreshSoon
    interval: 600
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.bottom: parent.bottom
    bar: root.bar
    // Armed is the same stock lock with its shackle open, in the urgent red,
    // and the number of armed chats beside it.
    text: root.armed ? root.lockOpen : root.lockClosed
    // Same glyph size as the stock status icons right of the clock (weather,
    // updates). The lock is narrower than those glyphs, so its slot is too,
    // which keeps the gaps on both sides of the clock equal.
    slotSize: Math.round(Style.bar.statusSlot * 0.71)
    fontSize: Style.font.caption
    active: root.armed
    useActiveColor: true
    dimmed: !root.available
    tooltipText: root.opened ? "" : !root.available
      ? "chat-sudo status unavailable\n(armed chats cannot be shown)"
      : root.armed
        ? (root.count === 1 ? "sudo armed for 1 chat" : "sudo armed for " + root.count + " chats")
          + (root.tip ? "\n" + root.tip : "") + "\nright-click: disarm all"
        : "sudo not armed"
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton && root.armed) root.disarm(null)
      else if (mouseButton !== Qt.MiddleButton) root.toggle()
    }
  }

  Text {
    id: countLabel
    visible: root.armed || !root.available
    anchors.left: button.right
    anchors.leftMargin: -Style.spaceReal(1)
    anchors.verticalCenter: button.verticalCenter
    text: root.countText
    font.family: button.fontFamily
    font.pixelSize: Style.font.caption
    color: root.available ? root.urgentColor : root.dim
    renderType: Text.NativeRendering

    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      onClicked: function(mouse) {
        if (mouse.button === Qt.RightButton && root.armed) root.disarm(null)
        else root.toggle()
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        if (dy !== 0) root.moveRow(dy)
        else if (dx !== 0) root.moveButton(dx)
      }
      onActivateRequested: if (root.cursorActive) root.activate(); else root.cursorActive = true
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: {
        var chat = root.chatAt(root.selectedIndex)
        if (root.cursorActive && chat && chat.armed) root.disarm(chat)
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(14)

        // ---------- Hero: lock + count · title/status · Disarm all ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, disarmAll.implicitHeight)

          // The bar's look at display size: the lock glyph, open and red with
          // the count beside it when armed.
          Row {
            id: heroIcon
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: root.armed ? root.lockOpen : root.lockClosed
              color: root.armed ? root.urgentColor : (root.available ? root.fg : root.dim)
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              visible: root.armed || !root.available
              textFormat: Text.PlainText
              text: root.countText
              color: root.available ? root.urgentColor : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
            }
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: disarmAll.visible ? disarmAll.left : parent.right
            anchors.rightMargin: disarmAll.visible ? Style.space(12) : 0
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              text: "Chat sudo"
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
              width: parent.width
            }

            Text {
              textFormat: Text.PlainText
              text: root.statusLine.toUpperCase()
              color: root.armed ? root.urgentColor : Qt.darker(root.fg, 1.4)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
              width: parent.width
            }
          }

          Button {
            id: disarmAll
            visible: root.armed
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: root.lockClosed
            text: "Disarm all"
            fontSize: Style.font.bodySmall
            iconSize: Style.font.body
            foreground: root.fg
            fontFamily: root.fontFamily
            horizontalPadding: Style.spacing.controlPaddingX
            verticalPadding: Style.spacing.controlPaddingY
            bordered: true
            onClicked: root.disarm(null)
          }
        }

        PanelSeparator {
          foreground: root.fg
        }

        ListView {
          id: chatList
          width: parent.width
          height: Math.min(contentHeight, Style.space(620))
          spacing: Style.space(6)
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          interactive: contentHeight > height
          model: root.chats
          currentIndex: root.cursorActive ? root.selectedIndex : -1
          onCurrentIndexChanged: if (currentIndex >= 0) Qt.callLater(keepCurrentVisible)
          function keepCurrentVisible() {
            if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)
          }

          delegate: Column {
            id: entry
            required property var modelData
            required property int index
            // Sections follow where the chat sat when the panel opened, so a
            // chat armed or disarmed meanwhile keeps its place.
            readonly property bool firstUnarmed: !modelData.section && (index === 0 || root.chats[index - 1].section)
            readonly property bool expanded: root.expandedPid === modelData.pid
            readonly property var buttons: root.rowButtons(modelData)

            width: ListView.view.width
            spacing: Style.space(6)

            PanelSeparator {
              visible: entry.firstUnarmed && index > 0
              foreground: root.fg
            }

            PanelSectionHeader {
              visible: index === 0 || entry.firstUnarmed
              text: entry.modelData.section ? "ARMED" : "CHATS"
              foreground: root.fg
              fontFamily: root.fontFamily
            }

            ChatRow {
              width: parent.width
              chat: entry.modelData
              rowIndex: entry.index
            }

            Row {
              id: buttonRow
              visible: entry.expanded
              width: parent.width
              spacing: Style.space(6)
              readonly property real cellWidth: (width - spacing * (entry.buttons.length - 1)) / entry.buttons.length

              Repeater {
                model: entry.expanded ? entry.buttons : []
                Button {
                  required property var modelData
                  required property int index
                  width: buttonRow.cellWidth
                  text: modelData.label
                  iconText: modelData.minutes < 0 ? root.lockClosed : ""
                  iconSize: Style.font.body
                  fontSize: Style.font.bodySmall
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  horizontalPadding: Style.space(4)
                  verticalPadding: Style.spacing.controlPaddingY + Style.space(2)
                  bordered: true
                  hasCursor: root.cursorActive && root.selectedIndex === entry.index && root.buttonIndex === index
                  onClicked: root.pressButton(entry.modelData, modelData)
                  onHovered: function(h) {
                    if (!h) return
                    root.cursorActive = true
                    root.selectedIndex = entry.index
                    root.buttonIndex = index
                  }
                }
              }
            }
          }
        }

        Text {
          textFormat: Text.PlainText
          visible: root.chats.length === 0
          text: root.available ? "No Claude Code chats are running"
            : "chat-sudo status failed: run `chat-sudo status --json` in a terminal to see why"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
          width: parent.width
        }
      }
    }
  }

  // Two-line chat row: lock · display name / status line. Click opens the
  // chat's buttons in place (Disarm too when it is armed).
  component ChatRow: CursorSurface {
    id: row
    required property var chat
    required property int rowIndex

    readonly property bool rowSelected: root.cursorActive && root.selectedIndex === rowIndex
    hasCursor: rowSelected && root.buttonIndex < 0
    current: root.expandedPid === chat.pid
    foreground: root.fg
    fill: root.hoverFill
    currentFill: root.selectedFill
    implicitHeight: rowContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse) {
        root.cursorActive = true
        root.selectedIndex = row.rowIndex
        if (root.expandedPid !== row.chat.pid) root.buttonIndex = -1
      }
      onClicked: root.toggleRow(row.rowIndex)
    }

    Item {
      id: rowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      implicitHeight: Math.max(rowIcon.implicitHeight, info.implicitHeight)

      Text {
        id: rowIcon
        textFormat: Text.PlainText
        text: row.chat.armed ? root.lockOpen : root.lockClosed
        color: row.chat.armed ? root.urgentColor : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        width: Style.font.heading * 1.2
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
      }

      Column {
        id: info
        spacing: Style.space(1)
        anchors.left: rowIcon.right
        anchors.leftMargin: Style.space(10)
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter

        Text {
          textFormat: Text.PlainText
          text: row.chat.name
          color: root.fg
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
          width: parent.width
        }
        Text {
          textFormat: Text.PlainText
          text: root.subtitle(row.chat)
          color: row.chat.armed ? root.urgentColor : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          width: parent.width
        }
      }
    }
  }
}
