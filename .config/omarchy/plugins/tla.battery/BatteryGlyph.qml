import QtQuick
import Quickshell
import qs.Commons as Commons
import "Model.js" as Model

// The sideways battery drawn by tla.battery, shared by the bar button and the
// panel's hero row: an outline with a terminal nub, a fill that moves in 5%
// steps, and the real percentage inside the body.
//
// Every edge is laid out in whole device pixels (the window's own ratio, 1.6
// on a 1.6-scaled output, not Screen.devicePixelRatio which reports 2), and
// the drawing is shifted onto the device grid wherever the item lands, so
// strokes stay crisp and the digits sit with the same space above and below.
// All sizes follow from the digits' height at fontPixelSize.
Item {
  id: root

  // 0..100, the real charge; the number shows this value.
  property int percent: 0
  property bool showNumber: true
  // Outline, fill, and the number over the empty part.
  property color color: "white"
  // The number over the filled part: the surface the battery sits on.
  property color cutColor: "black"
  property int fontPixelSize: 10
  property string fontFamily: "monospace"
  // Optional power profile ("power-saver", "balanced", "performance") shown
  // as the stock panel's icon inside the body, after the number, in
  // profileColor on a chip of cutColor so it reads on the empty part and on
  // any fill. Empty: no icon (the panel's battery).
  property string profile: ""
  property color profileColor: "white"
  property int profileIconSize: 9

  readonly property real dpr: {
    var w = QsWindow.window
    return w && w.devicePixelRatio > 0 ? w.devicePixelRatio : 1
  }
  function px(n) { return n / root.dpr }

  // Height of the flat-topped figures (1, 4, 7: the cap height, from the
  // baseline up) per pixel of font size, measured at 100x for precision as
  // BarIconButton does. Round figures overshoot it by a fraction of a pixel
  // at both ends, evenly.
  TextMetrics {
    id: figures
    font.family: root.fontFamily
    font.pixelSize: root.fontPixelSize * 100
    font.bold: true
    text: "147"
  }
  readonly property real figureHeightRatio: Math.max(0.3, -figures.tightBoundingRect.y / (root.fontPixelSize * 100))
  // Native text renders at whole logical font sizes only, so of the sizes
  // next to fontPixelSize take the one whose figure height lands nearest a
  // whole device pixel: with the baseline on a pixel edge, the top edge then
  // antialiases least (at 1.6: 10 gives 11.68 px, 11 gives 12.85 px).
  function figureError(size) {
    var h = size * figureHeightRatio * dpr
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
  // Figure height in whole device pixels, as the layout counts it.
  readonly property int digitPx: Math.max(6, Math.round(fontSize * figureHeightRatio * dpr))
  // Space between the digits and the fill's edge, the fill and the outline,
  // and the outline's width.
  readonly property int marginPx: Math.max(1, Math.round(digitPx / 10))
  readonly property int padPx: Math.max(1, Math.round(digitPx / 10))
  readonly property int strokePx: Math.max(2, Math.round(digitPx / 6))
  readonly property int bodyHeightPx: digitPx + 2 * (marginPx + padPx + strokePx)
  // The number and the icon sit side by side, centred together. The body
  // keeps its 2:1 shape unless "100" plus the icon needs more room, and then
  // widens by just that much, the same at every charge so the bar never
  // shifts.
  readonly property bool hasProfile: profile !== ""
  TextMetrics {
    id: hundred
    font.family: root.fontFamily
    font.pixelSize: root.fontSize
    font.bold: true
    text: Commons.I18n.formatNumber(100)
  }
  readonly property int hundredWidthPx: Math.ceil(hundred.advanceWidth * dpr)
  readonly property int profileGapPx: 2
  readonly property int profileSidePx: 2
  readonly property int profileSlotPx: hasProfile ? icon.slotWidthPx : 0
  readonly property int minInnerWidthPx: hasProfile ? hundredWidthPx + profileGapPx + profileSlotPx + 2 * profileSidePx : 0
  readonly property int bodyWidthPx: Math.max(2 * bodyHeightPx, minInnerWidthPx + 2 * (strokePx + padPx))
  readonly property int innerWidthPx: bodyWidthPx - 2 * (strokePx + padPx)
  readonly property int innerHeightPx: bodyHeightPx - 2 * (strokePx + padPx)
  readonly property int nubWidthPx: Math.max(2, Math.round(bodyHeightPx / 7))
  // Same parity as the body so the nub centres on a whole pixel.
  readonly property int nubHeightPx: {
    var n = Math.round(bodyHeightPx * 0.4)
    return (bodyHeightPx - n) % 2 === 0 ? n : n + 1
  }
  // Pixels left out at each outer corner, which is what reads as rounding.
  readonly property int cornerPx: Math.max(1, strokePx - 1)
  readonly property real steppedFraction: Math.round(Math.max(0, Math.min(100, percent)) / 5) * 5 / 100
  readonly property int fillWidthPx: Math.round(innerWidthPx * steppedFraction)

  implicitWidth: px(bodyWidthPx + nubWidthPx)
  implicitHeight: px(bodyHeightPx)
  width: implicitWidth
  height: implicitHeight

  // Offset that puts the drawing's top-left corner on a device pixel.
  property real snapX: 0
  property real snapY: 0
  function resnap() {
    // Scene coordinates of whichever window the item is in (the bar, or the
    // panel's own popup window, whose contentItem mapToItem rejects).
    var p
    try { p = root.mapToItem(null, 0, 0) } catch (e) { return }
    if (!p || !isFinite(p.x) || !isFinite(p.y)) return
    var nx = (Math.round(p.x * dpr) - p.x * dpr) / dpr
    var ny = (Math.round(p.y * dpr) - p.y * dpr) / dpr
    if (Math.abs(nx - snapX) > 0.001) snapX = nx
    if (Math.abs(ny - snapY) > 0.001) snapY = ny
  }
  // Any ancestor moving or scaling (bar neighbours resizing, the panel's
  // open animation) can change where the item falls on the grid.
  property var watched: []
  function watchAncestors() {
    for (var i = 0; i < watched.length; i++) {
      var o = watched[i]
      if (!o) continue
      o.xChanged.disconnect(root.resnap)
      o.yChanged.disconnect(root.resnap)
      o.scaleChanged.disconnect(root.resnap)
    }
    var list = []
    for (var it = root; it; it = it.parent) {
      it.xChanged.connect(root.resnap)
      it.yChanged.connect(root.resnap)
      it.scaleChanged.connect(root.resnap)
      list.push(it)
    }
    watched = list
    resnap()
  }
  Component.onCompleted: Qt.callLater(watchAncestors)
  onParentChanged: Qt.callLater(watchAncestors)
  onDprChanged: resnap()
  onWidthChanged: resnap()
  onHeightChanged: resnap()
  Component.onDestruction: {
    for (var i = 0; i < watched.length; i++) {
      var o = watched[i]
      if (!o) continue
      o.xChanged.disconnect(root.resnap)
      o.yChanged.disconnect(root.resnap)
      o.scaleChanged.disconnect(root.resnap)
    }
  }

  Item {
    id: canvas
    x: root.snapX
    y: root.snapY
    width: root.px(root.bodyWidthPx + root.nubWidthPx)
    height: root.px(root.bodyHeightPx)

    // The outline as four bars with the same notch at every corner.
    // Antialiasing is off throughout: every edge is on a device pixel, and
    // Qt's rectangle antialiasing would feather each one across two rows.
    Rectangle {
      antialiasing: false
      x: root.px(root.cornerPx)
      width: root.px(root.bodyWidthPx - 2 * root.cornerPx)
      height: root.px(root.strokePx)
      color: root.color
    }
    Rectangle {
      antialiasing: false
      x: root.px(root.cornerPx)
      y: root.px(root.bodyHeightPx - root.strokePx)
      width: root.px(root.bodyWidthPx - 2 * root.cornerPx)
      height: root.px(root.strokePx)
      color: root.color
    }
    Rectangle {
      antialiasing: false
      y: root.px(root.cornerPx)
      width: root.px(root.strokePx)
      height: root.px(root.bodyHeightPx - 2 * root.cornerPx)
      color: root.color
    }
    Rectangle {
      antialiasing: false
      x: root.px(root.bodyWidthPx - root.strokePx)
      y: root.px(root.cornerPx)
      width: root.px(root.strokePx)
      height: root.px(root.bodyHeightPx - 2 * root.cornerPx)
      color: root.color
    }

    Rectangle {
      // The terminal nub on the right end.
      antialiasing: false
      x: root.px(root.bodyWidthPx)
      y: root.px((root.bodyHeightPx - root.nubHeightPx) / 2)
      width: root.px(root.nubWidthPx)
      height: root.px(root.nubHeightPx)
      color: root.color
    }

    Item {
      id: inner
      x: root.px(root.strokePx + root.padPx)
      y: root.px(root.strokePx + root.padPx)
      width: root.px(root.innerWidthPx)
      height: root.px(root.innerHeightPx)

      Rectangle {
        antialiasing: false
        width: root.px(root.fillWidthPx)
        height: parent.height
        color: root.color
      }

      // The number twice: in the battery colour over the empty part, and in
      // the surface colour clipped to the filled part, so it reads on both.
      // The baseline sits on a whole pixel, marginPx + digitPx down from the
      // fill's top, so the figures have marginPx of fill above and below.
      Text {
        id: numberText
        visible: root.showNumber
        textFormat: Text.PlainText
        renderType: Text.NativeRendering
        text: Commons.I18n.formatNumber(root.percent)
        color: root.color
        font.family: root.fontFamily
        font.pixelSize: root.fontSize
        font.bold: true
        readonly property int widthPx: Math.round(implicitWidth * root.dpr)
        readonly property int groupPx: widthPx + (root.hasProfile ? root.profileGapPx + root.profileSlotPx : 0)
        x: root.px(Math.round((root.innerWidthPx - groupPx) / 2))
        y: root.px(root.marginPx + root.digitPx) - baselineOffset
      }

      Item {
        visible: root.showNumber
        width: root.px(root.fillWidthPx)
        height: parent.height
        clip: true

        Text {
          x: numberText.x
          y: numberText.y
          textFormat: Text.PlainText
          renderType: Text.NativeRendering
          text: numberText.text
          color: root.cutColor
          font: numberText.font
        }
      }

      Item {
        id: icon
        visible: root.hasProfile
        // The plugin's profile icons, the same ones the panel's profile
        // buttons use (Model.profileIcon): leaf, gauge, flame.
        readonly property string glyph: Model.profileIcon(root.profile)
        // Ink boxes, measured at 100x; the slot fits the widest of the three
        // so the number does not move when the profile changes.
        TextMetrics { id: inkNow; font.family: root.fontFamily; font.pixelSize: root.profileIconSize * 100; text: icon.glyph }
        TextMetrics { id: inkSaver; font.family: root.fontFamily; font.pixelSize: root.profileIconSize * 100; text: Model.profileIcon("power-saver") }
        TextMetrics { id: inkBalanced; font.family: root.fontFamily; font.pixelSize: root.profileIconSize * 100; text: Model.profileIcon("balanced") }
        TextMetrics { id: inkPerformance; font.family: root.fontFamily; font.pixelSize: root.profileIconSize * 100; text: Model.profileIcon("performance") }
        readonly property int slotWidthPx: Math.ceil(Math.max(inkSaver.tightBoundingRect.width, inkBalanced.tightBoundingRect.width, inkPerformance.tightBoundingRect.width) / 100 * root.dpr)
        readonly property int inkWidthPx: Math.round(inkNow.tightBoundingRect.width / 100 * root.dpr)
        readonly property int inkHeightPx: Math.round(inkNow.tightBoundingRect.height / 100 * root.dpr)
        readonly property real inkX: inkNow.tightBoundingRect.x / 100
        readonly property real inkY: inkNow.tightBoundingRect.y / 100

        x: numberText.x + root.px(numberText.widthPx + root.profileGapPx + Math.round((slotWidthPx - inkWidthPx) / 2))
        y: root.px(Math.round((root.innerHeightPx - inkHeightPx) / 2))
        width: root.px(inkWidthPx)
        height: root.px(inkHeightPx)

        // A chip of cutColor one device pixel around the ink: invisible on
        // the empty part, and on any fill (normal, green, red) it gives the
        // icon a dark ground, so its own colour is what reads.
        Rectangle {
          antialiasing: false
          x: -root.px(1)
          y: -root.px(1)
          width: parent.width + root.px(2)
          height: parent.height + root.px(2)
          color: root.cutColor
        }
        Text {
          id: glyphText
          textFormat: Text.PlainText
          renderType: Text.NativeRendering
          text: icon.glyph
          color: root.profileColor
          font.family: root.fontFamily
          font.pixelSize: root.profileIconSize
          x: root.px(Math.round(-icon.inkX * root.dpr))
          y: root.px(Math.round(-(baselineOffset + icon.inkY) * root.dpr))
        }
      }
    }
  }
}
