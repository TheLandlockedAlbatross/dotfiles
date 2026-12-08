import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "FeedModel.js" as FeedModel

// The "Updates" block grafted onto the bottom of the stock calendar column.
// It takes its colour, font and rail width from the stock panel it sits in,
// so it lines up with the year rail and the month row above it.
//
// Every string from a provider goes through a PlainText Text: none of it is
// ever read as markup.
Item {
  id: root

  required property var feed
  required property var stockPanel
  required property var strings
  // Called with an https url once it passes the check again.
  property var openUrl: null

  readonly property color fg: stockPanel && stockPanel.contentForeground !== undefined
    ? stockPanel.contentForeground : Commons.Color.foreground
  readonly property string fontFamily: stockPanel && stockPanel.contentFontFamily
    ? stockPanel.contentFontFamily : Style.font.family
  readonly property color muted: Qt.darker(fg, 1.5)
  readonly property color faint: Qt.darker(fg, 1.9)

  // The month grid's width, from the same metrics the stock panel lays its
  // rails out with; the column's width when a later version renames them.
  readonly property real railWidth: {
    var p = stockPanel
    if (p && p.cellWidth > 0 && p.weekColumnWidth > 0)
      return Math.min(width, p.weekColumnWidth + p.gutterWidth + 7 * p.cellWidth + 8 * p.cellSpacing)
    return width
  }
  // Rows paint their hover fill this far past the rail so their text, not
  // their fill, lines up with "2026" and the chevrons.
  readonly property int rowInset: Style.space(8)
  readonly property int maxListHeight: Style.space(330)

  readonly property bool hasItems: feed && feed.total > 0
  property var expanded: ({})
  // Providers showing every row rather than the first `rowLimit`.
  property var showAll: ({})
  readonly property int rowLimit: 5

  visible: hasItems
  width: parent ? parent.width : 0
  implicitHeight: hasItems ? block.y + block.height : 0
  height: implicitHeight

  // Test hook: scroll the row list to a fraction of its range.
  function scrollList(fraction) {
    list.contentY = Math.max(0, (list.contentHeight - list.height) * Math.min(1, Math.max(0, fraction)))
  }

  function toggleShowAll(provider) {
    var next = Object.assign({}, root.showAll)
    if (next[provider]) delete next[provider]
    else next[provider] = true
    root.showAll = next
  }

  function levelLabel(level) {
    if (level === "nobrainer") return root.strings.t("updates.level.nobrainer")
    if (level === "suggest") return root.strings.t("updates.level.suggest")
    return ""
  }

  function toggleExpanded(id) {
    var next = Object.assign({}, root.expanded)
    if (next[id]) delete next[id]
    else next[id] = true
    root.expanded = next
  }

  Item {
    id: block
    // Same gap the month grid keeps from the rail above it.
    y: Style.space(10)
    anchors.horizontalCenter: parent.horizontalCenter
    width: root.railWidth
    height: header.height + Style.space(8) + list.height

    PanelSeparator {
      id: rule
      foreground: root.fg
      strength: 0.1
    }

    Item {
      id: header
      y: rule.height + Style.space(12)
      width: parent.width
      height: headerLabel.implicitHeight

      PanelSectionHeader {
        id: headerLabel
        text: root.strings.t("updates.title").toUpperCase()
        foreground: root.fg
        fontFamily: root.fontFamily
        font.letterSpacing: 1
      }

      Text {
        anchors.right: parent.right
        anchors.baseline: headerLabel.baseline
        textFormat: Text.PlainText
        text: Commons.I18n.formatNumber(root.feed ? root.feed.total : 0)
        color: root.faint
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    Flickable {
      id: list
      y: header.y + header.height + Style.space(8)
      x: -root.rowInset
      width: parent.width + root.rowInset * 2
      height: Math.min(groups.implicitHeight, root.maxListHeight)
      contentWidth: width
      contentHeight: groups.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      interactive: contentHeight > height

      Behavior on height {
        NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
      }

      Column {
        id: groups
        width: list.width
        spacing: Style.space(10)

        Repeater {
          model: root.feed ? root.feed.view.groups : []

          Column {
            id: group
            required property var modelData
            width: groups.width
            spacing: Style.space(2)

            Item {
              width: parent.width
              height: Math.max(groupTitle.implicitHeight, dismissAll.implicitHeight)

              Text {
                id: groupTitle
                x: root.rowInset
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - root.rowInset * 2 - dismissAll.width - Style.space(8)
                textFormat: Text.PlainText
                elide: Text.ElideRight
                text: group.modelData.title.toUpperCase()
                color: root.muted
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.letterSpacing: 1
                font.bold: true
              }

              Button {
                id: dismissAll
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: root.strings.t("updates.dismissAll")
                tooltipText: root.strings.t("updates.dismissAllTip").arg(group.modelData.title)
                foreground: root.faint
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: root.rowInset
                verticalPadding: Style.space(2)
                onClicked: root.feed.dismiss(group.modelData.items.map(function(it) { return it.id }))
              }
            }

            readonly property int hidden: Math.max(0, modelData.items.length - root.rowLimit)
            readonly property bool all: !!root.showAll[modelData.provider]

            Repeater {
              model: group.all ? group.modelData.items : group.modelData.items.slice(0, root.rowLimit)

              UpdateRow {
                width: group.width
              }
            }

            Button {
              visible: group.hidden > 0
              x: root.rowInset + Style.space(7) + Style.space(10) - root.rowInset
              text: group.all
                ? root.strings.t("updates.showLess")
                : root.strings.tn("updates.showMore", group.hidden).arg(Commons.I18n.formatNumber(group.hidden))
              foreground: root.muted
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: root.rowInset
              verticalPadding: Style.space(3)
              onClicked: root.toggleShowAll(group.modelData.provider)
            }
          }
        }
      }
    }
  }

  // A soft edge where the list runs on below, so a cut row reads as "more"
  // rather than as clipping.
  Rectangle {
    id: fade
    readonly property color bg: Commons.Color.popups.background
    readonly property bool more: list.contentY + list.height < list.contentHeight - 1
    x: block.x + list.x
    y: block.y + list.y + list.height - height
    width: list.width
    height: Style.space(28)
    opacity: more ? 1 : 0
    visible: opacity > 0
    gradient: Gradient {
      GradientStop { position: 0.0; color: Qt.rgba(fade.bg.r, fade.bg.g, fade.bg.b, 0) }
      GradientStop { position: 1.0; color: fade.bg }
    }
    Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
  }

  component UpdateRow: CursorSurface {
    id: row
    required property var modelData
    readonly property bool isOpen: !!root.expanded[modelData.id]
    readonly property bool canExpand: modelData.why !== "" || modelData.summary.length > 60
    readonly property bool hot: rowMouse.containsMouse || expandButton.isHot || dismissButton.isHot
    readonly property string ageText: {
      var a = FeedModel.age(modelData.date, root.feed ? root.feed.now : Date.now())
      return a !== "" ? a : new Date(modelData.date).toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), "d MMM")
    }

    hasCursor: hot
    foreground: root.fg
    height: body.implicitHeight + Style.space(8) * 2

    Behavior on height {
      NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }
    clip: true

    MouseArea {
      id: rowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: if (root.openUrl) root.openUrl(row.modelData.url)

      PanelToolTip {
        visible: rowMouse.containsMouse
        text: root.strings.t("updates.openTip").arg(row.modelData.host)
        fontFamily: root.fontFamily
      }
    }

    // Level: a filled accent dot for a no-brainer, an accent ring for a
    // suggestion, a small faint dot for news. The slot is the same width for
    // all three so titles line up.
    Item {
      id: marker
      readonly property int slot: Style.space(7)
      readonly property string level: row.modelData.level
      x: root.rowInset
      y: Style.space(8) + Math.round((titleText.implicitHeight - slot) / 2)
      width: slot
      height: slot

      Rectangle {
        readonly property int d: marker.level === "info" ? Math.max(3, Style.space(4)) : marker.slot
        anchors.centerIn: parent
        width: d
        height: d
        radius: d / 2
        color: marker.level === "nobrainer" ? Commons.Color.accent
          : (marker.level === "info" ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.28) : "transparent")
        border.width: marker.level === "suggest" ? Math.max(1, Math.round(Style.spaceReal(1.5))) : 0
        border.color: Commons.Color.accent
      }
    }

    Column {
      id: body
      x: marker.x + marker.width + Style.space(10)
      y: Style.space(8)
      width: actions.x - x - Style.space(8)
      spacing: Style.space(3)

      Text {
        id: titleText
        width: parent.width
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: row.isOpen ? 3 : 1
        wrapMode: row.isOpen ? Text.Wrap : Text.NoWrap
        text: row.modelData.title
        color: row.hot ? Style.hoverStateColor(root.fg, Commons.Color.accent) : root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
      }

      Text {
        width: parent.width
        visible: text !== ""
        textFormat: Text.PlainText
        elide: Text.ElideRight
        wrapMode: row.isOpen ? Text.Wrap : Text.NoWrap
        maximumLineCount: row.isOpen ? 6 : 1
        text: row.isOpen ? row.modelData.summary : FeedModel.oneLine(row.modelData.summary)
        color: root.muted
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }

      Text {
        width: parent.width
        visible: row.isOpen && row.modelData.why !== ""
        topPadding: Style.space(3)
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        maximumLineCount: 6
        elide: Text.ElideRight
        text: root.strings.t("updates.why").arg(row.modelData.why)
        color: Style.selectedStateColor(root.fg, Commons.Color.accent)
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }

      Row {
        width: parent.width
        spacing: 0

        Text {
          id: levelWord
          visible: text !== ""
          textFormat: Text.PlainText
          text: root.levelLabel(row.modelData.level)
          color: Commons.Color.accent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          width: parent.width - (levelWord.visible ? levelWord.implicitWidth : 0)
          textFormat: Text.PlainText
          elide: Text.ElideMiddle
          text: (levelWord.visible ? "  ·  " : "") + row.modelData.host + "  ·  " + row.ageText
          color: root.faint
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }

    Row {
      id: actions
      x: row.width - width - root.rowInset + Style.space(4)
      y: Style.space(8) + Math.round((titleText.implicitHeight - height) / 2)
      spacing: Style.space(2)

      PanelActionButton {
        id: expandButton
        property bool isHot: false
        visible: row.canExpand
        opacity: row.hot || row.isOpen ? 1 : 0.45
        iconText: row.isOpen ? "󰅃" : "󰅀"
        tooltipText: row.isOpen ? root.strings.t("updates.less") : root.strings.t("updates.more")
        foreground: root.fg
        fontFamily: root.fontFamily
        onHovered: function(h) { expandButton.isHot = h }
        onClicked: root.toggleExpanded(row.modelData.id)
      }

      PanelActionButton {
        id: dismissButton
        property bool isHot: false
        opacity: row.hot ? 1 : 0.45
        iconText: "󰅖"
        tooltipText: root.strings.t("updates.dismiss")
        foreground: root.fg
        fontFamily: root.fontFamily
        onHovered: function(h) { dismissButton.isHot = h }
        onClicked: root.feed.dismiss([row.modelData.id])
      }
    }
  }
}
