.pragma library

// Feed contract for ~/.local/state/omarchy/brief/<provider>.json. Pure
// functions only, so tests/test_feed.mjs can run them under node.
//
// A file whose envelope breaks a rule is dropped whole; a bad item only
// drops that item. Reasons come back so the widget can log them once.

var LEVELS = { info: 0, suggest: 1, nobrainer: 2 }
var MAX_FILE_BYTES = 262144
var MAX_ITEMS = 200
var MAX_DISMISSED = 2000

var PROVIDER_RE = /^[a-z0-9][a-z0-9._-]{0,63}$/
var SOURCE_RE = /^[a-z0-9][a-z0-9._-]{0,31}$/
var ID_RE = /^[\x21-\x7e]{1,200}$/
var ISO_RE = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(\.\d{1,9})?)?(Z|[+-]\d{2}:?\d{2})$/
// https only, no userinfo, printable ASCII path. Hosts are names or bracketed v6.
var URL_RE = /^https:\/\/([A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?)*|\[[0-9A-Fa-f:.]+\])(?::\d{1,5})?(?:[\/?#][\x21-\x7e]*)?$/
// C0/C1 controls, and the bidi overrides and isolates that can make a
// title read differently from what it says.
var UNSAFE_RE = /[\u0000-\u001f\u007f-\u009f‪-‮⁦-⁩‎‏؜]/

// Counted by hand: the shell's V4 engine iterates strings by UTF-16 unit, so
// Array.from would count an emoji twice where Python (the scout) counts once.
function codePoints(s) {
  var str = String(s)
  var n = 0
  for (var i = 0; i < str.length; i++) {
    var c = str.charCodeAt(i)
    if (c >= 0xdc00 && c <= 0xdfff && i > 0) {
      var prev = str.charCodeAt(i - 1)
      if (prev >= 0xd800 && prev <= 0xdbff) continue
    }
    n++
  }
  return n
}

function isText(value, max, allowEmpty) {
  if (typeof value !== "string") return false
  if (!allowEmpty && value.trim().length === 0) return false
  if (UNSAFE_RE.test(value)) return false
  return codePoints(value) <= max
}

// Milliseconds since the epoch, or NaN. The fraction is cut to milliseconds
// and a +0000 offset gains its colon first: V4's Date.parse takes neither.
function parseIso(value) {
  if (typeof value !== "string") return NaN
  var m = ISO_RE.exec(value)
  if (!m) return NaN
  var frac = m[7] ? m[7].slice(0, 4) : ""
  var zone = m[8]
  if (zone !== "Z" && zone.indexOf(":") < 0) zone = zone.slice(0, 3) + ":" + zone.slice(3)
  var normalized = m[1] + "-" + m[2] + "-" + m[3] + "T" + m[4] + ":" + m[5] + ":" + (m[6] || "00") + frac + zone
  return Date.parse(normalized)
}

function urlHost(url) {
  var m = URL_RE.exec(String(url))
  if (!m) return ""
  var host = m[1].toLowerCase()
  return host.indexOf("www.") === 0 ? host.slice(4) : host
}

function isHttpsUrl(url) {
  return typeof url === "string" && url.length <= 2048 && URL_RE.test(url)
}

function fail(reason) {
  return { ok: false, error: reason, value: null }
}

// fileName is the bare name in the feed directory ("omarchy-scout.json").
function validateProvider(fileName, text) {
  if (typeof text !== "string") return fail("not text")
  if (text.length > MAX_FILE_BYTES) return fail("file over " + MAX_FILE_BYTES + " bytes")
  var data
  try { data = JSON.parse(text) } catch (e) { return fail("not JSON") }
  if (!data || typeof data !== "object" || Array.isArray(data)) return fail("top level is not an object")

  if (typeof data.provider !== "string" || !PROVIDER_RE.test(data.provider)) return fail("bad provider")
  if (fileName !== data.provider + ".json") return fail("provider does not match file name")
  if (!isText(data.title, 60, false)) return fail("bad title")
  var updated = parseIso(data.updated)
  if (isNaN(updated)) return fail("bad updated")
  if (!Array.isArray(data.items)) return fail("items is not an array")
  if (data.items.length > MAX_ITEMS) return fail("more than " + MAX_ITEMS + " items")

  // A bad item is dropped on its own; the file stays. The reasons come back
  // in `error` (with ok still true) so the widget can log them once.
  var seen = {}
  var items = []
  var dropped = []
  for (var i = 0; i < data.items.length; i++) {
    var it = data.items[i]
    var reason = itemError(it, seen)
    if (reason) { dropped.push("item " + i + ": " + reason); continue }
    seen[it.id] = true
    items.push({
      id: it.id,
      level: it.level,
      title: it.title,
      summary: it.summary,
      // "empty for info": an info item's why is not shown even if present.
      why: it.level === "info" ? "" : it.why,
      url: it.url,
      host: urlHost(it.url),
      source: it.source,
      date: parseIso(it.date)
    })
  }

  return {
    ok: true,
    error: dropped.length ? "dropped " + dropped.length + " item(s): " + dropped.join("; ") : "",
    dropped: dropped,
    value: { provider: data.provider, title: data.title, updated: updated, items: items }
  }
}

function itemError(it, seen) {
  if (!it || typeof it !== "object" || Array.isArray(it)) return "not an object"
  if (typeof it.id !== "string" || !ID_RE.test(it.id)) return "bad id"
  if (seen[it.id]) return "duplicate id"
  if (!LEVELS.hasOwnProperty(it.level)) return "bad level"
  if (!isText(it.title, 90, false)) return "bad title"
  if (!isText(it.summary, 240, true)) return "bad summary"
  if (!isText(it.why, 240, true)) return "bad why"
  if (!isHttpsUrl(it.url)) return "url is not https"
  if (typeof it.source !== "string" || !SOURCE_RE.test(it.source)) return "bad source"
  if (isNaN(parseIso(it.date))) return "bad date"
  return ""
}

function parseDismissed(text) {
  if (typeof text !== "string" || text === "") return []
  var data
  try { data = JSON.parse(text) } catch (e) { return [] }
  if (!Array.isArray(data)) return []
  var out = []
  for (var i = 0; i < data.length; i++)
    if (typeof data[i] === "string" && ID_RE.test(data[i])) out.push(data[i])
  return out.slice(-MAX_DISMISSED)
}

// Appends ids not already present and keeps the newest MAX_DISMISSED.
function addDismissed(list, ids) {
  var have = {}
  var out = (list || []).slice()
  for (var i = 0; i < out.length; i++) have[out[i]] = true
  for (var j = 0; j < ids.length; j++) {
    if (typeof ids[j] !== "string" || have[ids[j]]) continue
    have[ids[j]] = true
    out.push(ids[j])
  }
  return out.slice(-MAX_DISMISSED)
}

// providers: validated values; dismissed: array of ids. Groups with nothing
// left are dropped.
function buildView(providers, dismissed) {
  var gone = {}
  for (var i = 0; i < (dismissed || []).length; i++) gone[dismissed[i]] = true

  var groups = []
  var total = 0
  var nobrainers = 0
  for (var p = 0; p < providers.length; p++) {
    var src = providers[p]
    var items = []
    for (var k = 0; k < src.items.length; k++) {
      var it = src.items[k]
      if (gone[it.id]) continue
      items.push(it)
      if (it.level === "nobrainer") nobrainers++
    }
    if (items.length === 0) continue
    // Level first (nobrainer, suggest, info), then newest.
    items.sort(function(a, b) {
      return LEVELS[b.level] - LEVELS[a.level] || b.date - a.date || (a.id < b.id ? -1 : 1)
    })
    var newest = 0
    var groupNobrainers = 0
    for (var n = 0; n < items.length; n++) {
      newest = Math.max(newest, items[n].date)
      if (items[n].level === "nobrainer") groupNobrainers++
    }
    total += items.length
    groups.push({ provider: src.provider, title: src.title, newest: newest, nobrainers: groupNobrainers, items: items })
  }
  // Providers holding a no-brainer first, then by their newest item.
  groups.sort(function(a, b) {
    return (b.nobrainers > 0) - (a.nobrainers > 0) || b.newest - a.newest || (a.provider < b.provider ? -1 : 1)
  })
  return { groups: groups, total: total, nobrainers: nobrainers }
}

// "now", "5m", "3h", "2d", then a short date. Plain ASCII, no locale words.
function age(ms, nowMs) {
  var s = Math.max(0, Math.round((nowMs - ms) / 1000))
  if (s < 60) return "now"
  if (s < 3600) return Math.floor(s / 60) + "m"
  if (s < 86400) return Math.floor(s / 3600) + "h"
  if (s < 86400 * 30) return Math.floor(s / 86400) + "d"
  return ""
}

// One line for the collapsed row.
function oneLine(s) {
  return String(s).replace(/\s+/g, " ").trim()
}
