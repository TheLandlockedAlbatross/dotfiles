import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "FeedModel.js" as FeedModel

// tla.brief: the stock clock, plus an Updates feed.
//
// Nothing of the clock is copied. The stock omarchy.clock BarWidget.qml is
// loaded from the installed Omarchy every time the shell starts, so an
// Omarchy update changes the clock here exactly as it would on the stock bar.
// This file only:
//   - forwards the bar-widget contract (bar, settings, open/close/opened,
//     the open-panel mark) between the bar slot and the stock widget,
//   - makes this wrapper the popup's owner, so the bar's open-panel mark and
//     panel switching see the slot's own widget,
//   - appends UpdatesSection to the bottom of the calendar column once the
//     stock popup builds its (lazy) content,
//   - paints a small accent dot in the clock's right padding while any
//     undismissed item is a no-brainer.
//
// If a future stock popup is laid out differently enough that the column
// cannot be found, the clock and its calendar keep working and the Updates
// section is simply absent; a warning names what was not found.
BarWidget {
  id: root
  moduleName: "tla.brief"

  readonly property string stockDir: (Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy") + "/shell/plugins/panels/clock"
  readonly property var clock: clockLoader.status === Loader.Ready ? clockLoader.item : null

  property var stockPanel: null
  property var keyboardPanel: null
  property var calendarFlick: null
  property Item section: null
  property bool revealPending: false
  property string graftError: ""

  implicitWidth: clock ? clock.implicitWidth : 0
  implicitHeight: clock ? clock.implicitHeight : 0

  // ---- Bar-widget and popout contract, forwarded to the stock widget.
  readonly property bool opened: clock ? clock.opened === true : false
  readonly property real openPanelIndicatorWidth: clock ? clock.openPanelIndicatorWidth : 0
  readonly property real openPanelIndicatorHeight: clock ? clock.openPanelIndicatorHeight : 0
  readonly property bool popoutSwitchClosing: clock ? clock.popoutSwitchClosing === true : false

  function open() { if (clock) clock.open() }
  function close() { if (clock) clock.close() }
  function toggle() { if (clock) clock.togglePanel() }
  function togglePanel() { if (clock) clock.togglePanel() }
  function closeForPopoutSwitch() { if (clock) clock.closeForPopoutSwitch() }
  // The stock widget's IPC relays these to every instance by module name,
  // which is now this wrapper's.
  function refresh() { if (clock) clock.refresh() }
  // 4.6: omarchy-clock-resync.service calls `omarchy.clock resync` after a
  // wake or clock step; the stock IPC relays it here by module name.
  function resync() { if (clock && typeof clock.resync === "function") clock.resync() }
  function cycleFormat() { if (clock) clock.cycleFormat() }
  function toggleWeekStart() { if (clock) clock.toggleWeekStart() }

  // Open the calendar with the Updates section in view.
  function openUpdates() {
    root.revealPending = true
    if (!root.opened) root.open()
    Qt.callLater(root.revealUpdates)
  }

  function revealUpdates() {
    if (!root.revealPending) return
    var flick = root.calendarFlick
    if (!flick || !root.section) return
    root.revealPending = false
    var target = Math.max(0, Math.min(root.section.y, flick.contentHeight - flick.height))
    flick.contentY = target
  }

  function openUrl(url) {
    if (!FeedModel.isHttpsUrl(url)) return
    Util.execArgv(["xdg-open", String(url)])
    root.close()
  }

  // ---- Wiring the stock widget and its panel.
  Binding { target: root.clock; property: "bar"; value: root.bar; when: root.clock !== null }
  Binding { target: root.clock; property: "settings"; value: root.settings; when: root.clock !== null }
  Binding { target: root.clock; property: "fixedEdge"; value: root.fixedEdge; when: root.clock !== null }
  Binding { target: root.clock; property: "moduleName"; value: root.moduleName; when: root.clock !== null }

  function findStockPanel() {
    if (!clock) return null
    var kids = clock.children
    for (var i = 0; i < kids.length; i++) {
      var k = kids[i]
      if (k && "source" in k && String(k.source).match(/\/Panel\.qml$/) && k.item) return k.item
    }
    return null
  }

  function findKeyboardPanel(panel) {
    var data = panel ? panel.data : []
    for (var i = 0; i < data.length; i++) {
      var d = data[i]
      if (d && "loadedContent" in d && typeof d.ensureContent === "function") return d
    }
    return null
  }

  function findCalendar(content) {
    if (!content) return null
    var kids = content.children
    for (var i = 0; i < kids.length; i++) {
      var f = kids[i]
      if (!f || !("contentY" in f) || !f.contentItem) continue
      var inner = f.contentItem.children
      for (var j = 0; j < inner.length; j++) {
        var c = inner[j]
        if (c && "spacing" in c && !("model" in c) && c.children.length > 2) return { flick: f, column: c }
      }
    }
    return null
  }

  function wireStock() {
    var panel = findStockPanel()
    if (!panel) { root.noteGraftError("stock clock panel"); return }
    root.stockPanel = panel
    // Settings written from the calendar (week start, birth year) go to this
    // widget's own shell.json entry.
    if ("moduleName" in panel) panel.moduleName = root.moduleName
    if ("hostWidget" in panel) panel.hostWidget = root
    root.keyboardPanel = findKeyboardPanel(panel)
    if (!root.keyboardPanel) root.noteGraftError("keyboard panel")
    graft()
  }

  function graft() {
    var kp = root.keyboardPanel
    if (!kp || !kp.loadedContent) return
    var found = findCalendar(kp.loadedContent)
    if (!found) { root.noteGraftError("calendar column"); return }
    root.calendarFlick = found.flick
    if (root.section && root.section.parent === found.column) return
    if (root.section) root.section.destroy()
    root.section = sectionComponent.createObject(found.column, {
      feed: feed, stockPanel: root.stockPanel, strings: strings, openUrl: root.openUrl
    })
    Qt.callLater(root.revealUpdates)
  }

  function noteGraftError(what) {
    if (root.graftError === what) return
    root.graftError = what
    console.warn("tla.brief: " + what + " not found in the stock clock; Updates section not shown")
  }

  Connections {
    target: root.stockPanel
    ignoreUnknownSignals: true
    // The stock widget re-injects itself as host on every bar or settings
    // change; the bar must keep seeing this wrapper as the owner.
    function onHostWidgetChanged() {
      if (root.stockPanel.hostWidget !== root) root.stockPanel.hostWidget = root
    }
  }

  Connections {
    target: root.keyboardPanel
    ignoreUnknownSignals: true
    function onLoadedContentChanged() { root.graft() }
  }

  onOpenedChanged: if (opened && revealPending) Qt.callLater(revealUpdates)

  Loader {
    id: clockLoader
    anchors.fill: parent
    source: Util.fileUrl(root.stockDir + "/BarWidget.qml")
    onLoaded: Qt.callLater(root.wireStock)
    onStatusChanged: if (status === Loader.Error) console.warn("tla.brief: could not load the stock clock from " + root.stockDir)
  }

  Feed { id: feed }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  Component {
    id: sectionComponent
    UpdatesSection {}
  }

  // ---- The quiet marker. Only for no-brainers, steady, in the accent, in
  //      the clock's own padding so the clock does not move off center.
  Item {
    id: marker
    readonly property bool shown: feed.nobrainers > 0 && root.clock !== null
    readonly property int d: Math.max(4, Style.space(5))
    readonly property real pad: root.clock ? Math.max(0, (root.width - root.openPanelIndicatorWidth) / 2) : 0

    visible: shown
    z: 10
    // Horizontal bar: the right padding, full height, as the hit area.
    // Vertical bar: the strip under the stack.
    x: root.vertical ? 0 : root.width - width
    y: root.vertical ? root.height - height : 0
    width: root.vertical ? root.width : Math.max(pad, d + Style.space(4))
    height: root.vertical ? Math.max(Style.space(8), d + Style.space(4)) : root.height

    Rectangle {
      width: marker.d
      height: marker.d
      radius: marker.d / 2
      color: Commons.Color.accent
      x: Math.round((marker.width - width) / 2)
      y: Math.round((marker.height - height) / 2)
    }

    MouseArea {
      id: markerMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.openUpdates()
      onContainsMouseChanged: {
        if (!root.bar) return
        if (containsMouse && typeof root.bar.showTooltip === "function")
          root.bar.showTooltip(marker, strings.tn("indicator.tip", feed.nobrainers).arg(Commons.I18n.formatNumber(feed.nobrainers)))
        else if (typeof root.bar.hideTooltip === "function")
          root.bar.hideTooltip(marker)
      }
    }
  }

  ShellIpc {
    target: "tla.brief"
    function openUpdates(): void { root.openUpdates() }
    function rescan(): void { feed.rescan() }
    // For scripts: the same write a row's dismiss button makes.
    function dismiss(id: string): void { feed.dismiss([id]) }
    // Test hook: expand a row in this instance's popup.
    function expand(id: string): void { if (root.section) root.section.toggleExpanded(id) }
    // Test hook: scroll the Updates list, 0 to 100 percent.
    function scrollList(percent: int): void { if (root.section) root.section.scrollList(percent / 100) }
    function showAll(provider: string): void { if (root.section) root.section.toggleShowAll(provider) }
    function status(): string {
      var win = root.QsWindow.window
      return JSON.stringify({
        screen: win && win.screen ? win.screen.name : "",
        total: feed.total, nobrainers: feed.nobrainers,
        grafted: root.section !== null, graftError: root.graftError
      })
    }
  }
}
