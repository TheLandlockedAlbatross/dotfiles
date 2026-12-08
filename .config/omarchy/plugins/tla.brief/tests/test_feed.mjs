// node tests/test_feed.mjs  (from the plugin directory or anywhere)
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { dirname, join } from "node:path"
import assert from "node:assert/strict"

const here = dirname(fileURLToPath(import.meta.url))
const src = readFileSync(join(here, "..", "FeedModel.js"), "utf8").replace(/^\.pragma library\s*$/m, "")
const M = new Function(src + "\nreturn { validateProvider, parseDismissed, addDismissed, buildView, parseIso, urlHost, isHttpsUrl, age, oneLine, MAX_DISMISSED }")()

let failures = 0
function test(name, fn) {
  try { fn(); console.log("ok   " + name) }
  catch (e) { failures++; console.log("FAIL " + name + "\n     " + e.message) }
}

const item = (over = {}) => Object.assign({
  id: "gh:pr:1", level: "suggest", title: "A title", summary: "A summary", why: "Because",
  url: "https://github.com/basecamp/omarchy/pull/1", source: "github", date: "2026-12-01T10:00:00Z"
}, over)
const file = (items, over = {}) => JSON.stringify(Object.assign({
  provider: "fixture", title: "Fixture", updated: "2026-12-03T12:00:00+00:00", items
}, over))
const ok = (text, name = "fixture.json") => M.validateProvider(name, text)
// An item-level failure keeps the file and drops only that item.
const dropped = (text) => { const r = ok(text); return r.ok && r.value.items.length === 0 && r.dropped.length === 1 }

test("valid file passes", () => {
  const r = ok(file([item()]))
  assert.equal(r.ok, true, r.error)
  assert.equal(r.value.items[0].host, "github.com")
})
test("file name must match provider", () => assert.equal(ok(file([item()]), "other.json").ok, false))
test("dismissed.json is never a provider", () => assert.equal(ok("[]", "dismissed.json").ok, false))
test("bad JSON", () => assert.equal(ok("{").ok, false))
test("array top level", () => assert.equal(ok("[]").ok, false))
test("bad provider id", () => assert.equal(ok(file([], { provider: "../x" }), "../x.json").ok, false))
test("empty items ok", () => assert.equal(ok(file([])).ok, true))
test("title cap 90 code points", () => {
  assert.equal(ok(file([item({ title: "x".repeat(90) })])).ok, true)
  assert.ok(dropped(file([item({ title: "x".repeat(91) })])))
  // 90 emoji = 180 UTF-16 units, still 90 code points
  assert.equal(ok(file([item({ title: "😀".repeat(90) })])).ok, true)
})
test("summary and why cap 240", () => {
  assert.ok(dropped(file([item({ summary: "s".repeat(241) })])))
  assert.ok(dropped(file([item({ why: "w".repeat(241) })])))
  assert.equal(ok(file([item({ summary: "", why: "" })])).ok, true)
})
test("empty title dropped", () => assert.ok(dropped(file([item({ title: "  " })]))))
test("bad level dropped", () => assert.ok(dropped(file([item({ level: "urgent" })]))))
test("duplicate id drops the second only", () => {
  const r = ok(file([item(), item({ title: "second" })]))
  assert.equal(r.ok, true)
  assert.equal(r.value.items.length, 1)
  assert.equal(r.value.items[0].title, "A title")
})
test("control chars and bidi overrides rejected", () => {
  assert.ok(dropped(file([item({ title: "a\nb" })])))
  assert.ok(dropped(file([item({ summary: "a\u202eb" })])))
  assert.ok(dropped(file([item({ why: "a\u0000" })])))
})
test("markup-shaped text passes validation as plain text", () => {
  const r = ok(file([item({ title: '<img src="https://example.invalid/t">' })]))
  assert.equal(r.ok, true)
  assert.equal(r.value.items[0].title, '<img src="https://example.invalid/t">')
})
test("urls: https only, any host, no userinfo, no spaces", () => {
  assert.equal(M.isHttpsUrl("https://www.reddit.com/r/omarchy/comments/abc/x/"), true)
  assert.equal(M.isHttpsUrl("https://example.org:8443/a?b=c#d"), true)
  assert.equal(M.isHttpsUrl("https://[2001:db8::1]/x"), true)
  assert.equal(M.isHttpsUrl("http://github.com/"), false)
  assert.equal(M.isHttpsUrl("javascript:alert(1)"), false)
  assert.equal(M.isHttpsUrl("file:///etc/passwd"), false)
  assert.equal(M.isHttpsUrl("https://user@evil.example/"), false)
  assert.equal(M.isHttpsUrl("https://a.example/ b"), false)
  assert.equal(M.isHttpsUrl("https://a.example/\n"), false)
  assert.equal(M.isHttpsUrl("-https://a.example/"), false)
  assert.equal(M.isHttpsUrl("https://" + "a".repeat(2050)), false)
  assert.equal(M.urlHost("https://www.reddit.com/r/x"), "reddit.com")
  assert.equal(M.urlHost("https://Old.Reddit.com"), "old.reddit.com")
})
test("source is a short token, not only github/reddit", () => {
  assert.equal(ok(file([item({ source: "hackernews" })])).ok, true)
  assert.ok(dropped(file([item({ source: "Git Hub" })])))
})
test("iso dates", () => {
  assert.ok(!isNaN(M.parseIso("2026-12-03T12:00:00Z")))
  assert.ok(!isNaN(M.parseIso("2026-12-03T12:00:00.123456+00:00")))
  assert.ok(!isNaN(M.parseIso("2026-12-03T12:00:00-0500")))
  assert.ok(isNaN(M.parseIso("2026-12-03")))
  assert.ok(isNaN(M.parseIso("yesterday")))
  assert.ok(isNaN(M.parseIso("2026-13-45T99:00:00Z")))
  assert.equal(M.parseIso("2026-12-03T12:00:00.5+01:00"), Date.parse("2026-12-03T11:00:00.500Z"))
})
test("info why is not shown", () => {
  assert.equal(ok(file([item({ level: "info", why: "x" })])).value.items[0].why, "")
})
test("item cap", () => {
  const many = Array.from({ length: 201 }, (_, i) => item({ id: "i" + i }))
  assert.equal(ok(file(many)).ok, false)
})
test("oversize file", () => assert.equal(ok(" ".repeat(262145)).ok, false))

test("bad item dropped, good items kept, reason reported", () => {
  const r = ok(file([item({ id: "good" }), item({ id: "bad", url: "http://x.example/" })]))
  assert.equal(r.ok, true)
  assert.deepEqual(r.value.items.map(i => i.id), ["good"])
  assert.match(r.error, /item 1: url is not https/)
})
test("rows ordered by level then newest; providers with nobrainers first", () => {
  const a = ok(file([
    item({ id: "i-new", level: "info", date: "2026-12-03T00:00:00Z" }),
    item({ id: "s-old", level: "suggest", date: "2026-11-01T00:00:00Z" }),
    item({ id: "n-old", level: "nobrainer", date: "2026-10-01T00:00:00Z" }),
    item({ id: "s-new", level: "suggest", date: "2026-12-02T00:00:00Z" }),
  ])).value
  const b = ok(file([item({ id: "b", level: "info", date: "2026-12-05T00:00:00Z" })], { provider: "beta", title: "Beta" }), "beta.json").value
  let v = M.buildView([b, a], [])
  assert.deepEqual(v.groups.map(g => g.provider), ["fixture", "beta"])
  assert.deepEqual(v.groups[0].items.map(i => i.id), ["n-old", "s-new", "s-old", "i-new"])
  v = M.buildView([b, a], ["n-old"])
  assert.deepEqual(v.groups.map(g => g.provider), ["beta", "fixture"])
})
test("buildView groups and drops dismissed", () => {
  const a = ok(file([
    item({ id: "a1", date: "2026-12-01T00:00:00Z", level: "info" }),
    item({ id: "a2", date: "2026-12-02T00:00:00Z", level: "nobrainer" }),
  ])).value
  const b = ok(file([item({ id: "b1", date: "2026-12-03T00:00:00Z" })], { provider: "beta", title: "Beta" }), "beta.json").value
  let v = M.buildView([a, b], [])
  // Fixture holds the no-brainer, so it leads despite Beta's newer item.
  assert.deepEqual(v.groups.map(g => g.title), ["Fixture", "Beta"])
  assert.deepEqual(v.groups[0].items.map(i => i.id), ["a2", "a1"])
  assert.equal(v.nobrainers, 1)
  assert.equal(v.total, 3)
  v = M.buildView([a, b], ["a2", "b1"])
  assert.deepEqual(v.groups.map(g => g.title), ["Fixture"])
  assert.equal(v.nobrainers, 0)
})
test("dismissed list parse, append, cap", () => {
  assert.deepEqual(M.parseDismissed('["a", 3, "b c", "d"]'), ["a", "d"])
  assert.deepEqual(M.parseDismissed("{}"), [])
  assert.deepEqual(M.addDismissed(["a"], ["a", "b"]), ["a", "b"])
  const big = Array.from({ length: M.MAX_DISMISSED }, (_, i) => "x" + i)
  const out = M.addDismissed(big, ["new"])
  assert.equal(out.length, M.MAX_DISMISSED)
  assert.equal(out[out.length - 1], "new")
})
test("age and oneLine", () => {
  const now = Date.parse("2026-12-03T12:00:00Z")
  assert.equal(M.age(now - 30e3, now), "now")
  assert.equal(M.age(now - 5 * 60e3, now), "5m")
  assert.equal(M.age(now - 3 * 3600e3, now), "3h")
  assert.equal(M.age(now - 2 * 86400e3, now), "2d")
  assert.equal(M.oneLine("  a   b "), "a b")
})

console.log(failures ? failures + " failed" : "all passed")
process.exit(failures ? 1 : 0)
