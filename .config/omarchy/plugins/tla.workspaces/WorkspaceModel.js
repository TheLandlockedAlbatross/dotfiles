.pragma library

// Pure helpers for the decade workspace widget, kept free of QML so they can
// be tested with plain node (tests/run.js).
//
// workspace-map.sh owns the data: ~/.local/state/hypr/workspace-map-slots maps
// a slot index to the monitor description that owns that decade
// ("1<TAB>AOC Q27G3G3R3 QOWP3JA001548" = workspaces 11-20), and
// ~/.local/state/hypr/workspace-map-mode holds the mode (missing = decade).

var DEFAULT_DECADE_SIZE = 10

// "0\tDesc A\n1\tDesc B\n" -> { 0: "Desc A", 1: "Desc B" }. Malformed lines are skipped.
function parseSlots(text) {
  var slots = {}
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    var tab = line.indexOf("\t")
    if (tab <= 0) continue
    var index = Number(line.slice(0, tab))
    var owner = line.slice(tab + 1).replace(/^\s+|\s+$/g, "")
    if (!isFinite(index) || index < 0 || Math.floor(index) !== index || owner.length === 0) continue
    slots[index] = owner.slice(0, 200)
  }
  return slots
}

function parseMode(text) {
  var mode = String(text || "").replace(/^\s+|\s+$/g, "")
  return mode.length > 0 ? mode : "decade"
}

function slotIndex(id, decadeSize) {
  var size = decadeSize > 0 ? decadeSize : DEFAULT_DECADE_SIZE
  return Math.floor((id - 1) / size)
}

// Where workspace `id` sits relative to its owner.
//   hostDescription        description of the monitor showing it now
//   connectedDescriptions  descriptions of every connected monitor
// Returns { displaced, owner, ownerConnected }. Only decade mode has owners;
// split modes and workspaces outside the slot table are never displaced.
function placement(id, hostDescription, slots, mode, connectedDescriptions, decadeSize) {
  var result = { displaced: false, owner: "", ownerConnected: false }
  if (parseMode(mode) !== "decade" || !(id > 0) || !slots) return result
  var owner = slots[slotIndex(id, decadeSize)]
  if (!owner) return result
  result.owner = owner
  var connected = connectedDescriptions || []
  for (var i = 0; i < connected.length; i++) {
    if (connected[i] === owner) { result.ownerConnected = true; break }
  }
  result.displaced = !!hostDescription && hostDescription !== owner
  return result
}

// What a workspace button shows.
//   style "position" (default)  its place within the decade, the digit you
//                               press to reach it: 11 -> 1, 20 -> 0. Every
//                               display reads 1 2 ... 9 0.
//   style "number"              the real workspace number: 11, 20.
// A borrowed workspace always shows its real number, since its position digit
// would repeat one of the host display's own.
function labelStyle(value) {
  var style = String(value === undefined || value === null ? "" : value).toLowerCase()
  return style === "number" || style === "numbers" || style === "real" || style === "id" ? "number" : "position"
}

function label(id, displaced, decadeSize, style) {
  if (displaced || labelStyle(style) === "number") return String(id)
  var size = decadeSize > 0 ? decadeSize : DEFAULT_DECADE_SIZE
  var digit = id % size
  return String(digit === 0 && size === 10 ? 0 : digit)
}

// Tooltip text. Plain strings here rather than a translations file: the
// shell's Translations type only exists from Omarchy 4.5, and this widget also
// runs on 4.0.
function tooltip(id, place) {
  if (!place || !place.displaced) return "Workspace " + id
  var owner = place.owner || "an unknown display"
  return place.ownerConnected
    ? "Workspace " + id + " is away from home\nIt belongs on " + owner + " but was moved to this display."
    : "Workspace " + id + " is borrowed\nIts own display (" + owner + ") is disconnected, so it is shown here.\nIt moves back when that display returns."
}

// Whether a Hyprland raw event should make this bar ask Hyprland for fresh
// monitor and workspace lists. Quickshell keeps both up to date from events
// alone, except where an event does not say enough:
//   monitor*           a display came or went, so workspaces changed monitor
//   moveworkspacev2    a workspace moved to another monitor
//   changeworkspaceid  a workspace changed number
//   configreloaded     monitor and workspace rules may have changed
//   workspacev2        Quickshell credits every switch to the focused monitor
//                      and misses the workspace another monitor falls back to.
//                      Every bar shares the answer, so only the bar on the
//                      focused monitor asks.
// Hyprland also sends the v1 forms (moveworkspace, workspace) next to the v2
// ones; only the v2 forms count, so one change asks once.
//   workspacev2 / createworkspacev2 naming a special or named workspace: every
//                      bar asks. Hyprland 0.57 sends "special:x,special:x" and
//                      "notes,notes" where 0.56 sent "-98,special:x" and
//                      "-1337,notes", and Quickshell keys its workspace
//                      list by the leading number, so only a fresh list from
//                      Hyprland is right for those (see eventWorkspace).
// `eventData` is optional; without it the behaviour is the 0.56-era one.
function needsRefresh(eventName, onFocusedMonitor, eventData) {
  var name = String(eventName === undefined || eventName === null ? "" : eventName)
  if (name.indexOf("monitor") === 0) return true
  if (name === "moveworkspacev2" || name === "changeworkspaceid" || name === "configreloaded") return true
  if ((name === "workspacev2" || name === "createworkspacev2") && eventData !== undefined && eventData !== null) {
    if (!eventWorkspace(eventData).numbered) return true
  }
  if (name === "workspacev2") return onFocusedMonitor === true
  return false
}

// The workspace a socket2 v2 payload ("A,NAME") names, on both payload forms:
//   0.56  "ID,NAME"                     "5,5"  "-98,special:scratch"              "-1337,notes"
//   0.57  "ADDRESSABLENAME,DISPLAYNAME"  "5,5"  "special:scratch,special:scratch"  "notes,notes"
// (0.57.2 HLWorkspace.cpp / Monitor.cpp post "{addressableName},{displayName}";
// a special workspace's display name keeps its "special:" prefix there.)
// Returns { id, name, special, numbered }: id is the positive workspace number
// for a numbered workspace and 0 otherwise.
function eventWorkspace(data) {
  var text = String(data === undefined || data === null ? "" : data)
  var comma = text.indexOf(",")
  var head = comma < 0 ? text : text.slice(0, comma)
  var tail = comma < 0 ? "" : text.slice(comma + 1)
  var result = { id: 0, name: tail, special: false, numbered: false }
  if (/^-?[0-9]+$/.test(head)) {
    var n = Number(head)
    if (n > 0) { result.id = n; result.numbered = true }
    else result.special = tail.indexOf("special:") === 0
    if (result.special) result.name = tail.slice(8)
  } else if (head.indexOf("special:") === 0) {
    result.special = true
    result.name = head.slice(8)
  }
  return result
}
