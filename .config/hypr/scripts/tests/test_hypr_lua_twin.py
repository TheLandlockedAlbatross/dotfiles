"""Tests for the Lua port converter (hypr_lua_convert.py) and the twin writer (hypr_lua_twin.py).

Everything runs on temporary folders; the real ~/.config/hypr is only read (byte-identity check of
the per-machine twins against lua-port/). Nothing is executed as Lua except string literals, which
are evaluated by a standalone `lua` (when installed) to check the escaping round trip.
"""

import os
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, SCRIPTS)
import hypr_lua_convert as hlc  # noqa: E402
import hypr_lua_twin as twin  # noqa: E402

TWIN = os.path.join(SCRIPTS, "hypr_lua_twin.py")
LUA = shutil.which("lua") or shutil.which("lua5.4")
HYPR = os.path.expanduser("~/.config/hypr")
PER_MACHINE = ["monitors", "conf.d/00-local", "conf.d/50-monitor-scale", "conf.d/50-phone-hop",
               "conf.d/51-phone-hop-keys", "conf.d/60-bitwarden", "ffx-windows", "droid-windows",
               "stockpanel-windows"]

# (name, hyprlang bytes): each must give Lua that parses, or be refused with the old twin kept
CASES = [
    ("v2rule", b"windowrule = float, class:^(foo)$\n"),
    ("ruledash", b"windowrule = match:class foo, border-size 2\n"),
    ("endbr", b'env = X,a"]=\n'),
    ("crlf", b"env = A,b\r\nmonitor = DP-1, 1920x1080, 0x0, 1\r\n"),
    ("cr", b"env = A,b\rmonitor = DP-1,preferred,auto,1\r"),
    ("quotes", b"exec-once = notify-send \"a]]b\" 'c' \\\\n\n"),
    ("blank", b"monitor =\n"),
    ("unk", b"misc:vfr = 1\n"),
    ("anim1", b"animation = windows\n"),
    ("long", b"env = L," + b"x" * 20000 + b"\n"),
    ("lead", b'exec-once = ["x"]\n'),
    ("unicode", "env = Ü,日本​\n".encode()),
    ("badutf", b"env = A,\xff\xfe\n"),
    ("ctrl", b"env = A,a\x01b\x7f\n"),
    ("bindq", b'bind = SUPER, Q, exec, echo "]]"\n'),
    ("matchkey", b'windowrule = match:class foo, match:title "x", float on\n'),
    ("tagplus", b"windowrule = match:class x, tag +foo\n"),
    ("ws", b"workspace = 1, monitor:DP-1, default:true, layoutopt:orientation:left\n"),
    ("bezier", b"bezier = a, 0.1, 0.2\n"),
    ("mon_desc", b'monitor = desc:AOC Q27 "X", 2560x1440@180, 0x0, 1, vrr, 1\n'),
    ("varloop", b"$a = $b\n$b = $a\nenv = X,$a\n"),
    ("commentbr", b"env = A,b #]==] --[[\n#--[[ open\nenv = C,d\n"),
    ("commentcr", b'env = A,b # x\rhl.exec_cmd("boom")\n'),
    ("matchdash", b"windowrule = match:initial-title x, float on\n"),
    ("effnum", b"windowrule = match:class x, opacity 0.9 0.8, rounding abc\n"),
    ("bindkeyq", b'bind = SUPER, ", exec, x\n'),
    ("monscale", b"monitor = DP-1, 1920x1080, 0x0, 1.\n"),
    ("monnan", b"monitor = DP-1, 1920x1080, 0x0, nan\n"),
    ("envnoval", b"env = FOO\n"),
    ("bindmods", b"bind = $mainMod, Q, killactive\n"),
    ("bindbad", b"bind = SUPER, Q, togglespecialworkspace\n"),
    ("nested", b"source = ~/.config/hypr/x.conf\n"),
    ("execbr", b'exec-once = a"]=]\n'),
    ("execnewline", b"exec-once = a \\\n"),
    ("block", b"general {\n  gaps_in = 3\n}\n"),
    ("fsstate", b"bindd = SUPER CTRL, F, Tiled, fullscreenstate, 0 2\n"),
    ("fsbad", b"bindd = SUPER CTRL, F, Tiled, fullscreenstate, x\n"),
    ("keyword", b"bind = SUPER, end, exec, x\nwindowrule = match:class x, end 1\n"),
]

OLD = "-- old twin\nreturn 1\n"


def read(path):
    with open(path, encoding="utf-8", errors="surrogateescape") as f:
        return f.read()


def luac_ok(path):
    luac = hlc.find_luac()
    if not luac:
        return hlc.lua_sanity(read(path)) is None
    return subprocess.run([luac, "-p", path], capture_output=True).returncode == 0


class TwinSandbox(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="hypr-lua-twin-test.")
        self.hypr = os.path.join(self.tmp, "hypr")
        os.makedirs(os.path.join(self.hypr, "conf.d"))
        os.makedirs(os.path.join(self.hypr, "lua-port", "conf.d"))
        self.log = os.path.join(self.tmp, "twin.log")
        self.env = dict(os.environ, HYPR_CONF_DIR=self.hypr, HYPR_LUA_TWIN_LOG=self.log)
        self.env.pop("HYPR_PORT_DIR", None)
        self.env.pop("HYPR_LUA_TWIN", None)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_twin(self, *args, env=None):
        return subprocess.run([sys.executable, "-I", TWIN, *args], capture_output=True, text=True,
                              env=env or self.env, cwd=self.tmp)

    def case(self, name, data):
        conf = os.path.join(self.hypr, "conf.d", name + ".conf")
        lua = os.path.join(self.hypr, "lua-port", "conf.d", name + ".lua")
        with open(conf, "wb") as f:
            f.write(data)
        with open(lua, "w") as f:
            f.write(OLD)
        return conf, lua


class TestReproducers(TwinSandbox):
    def test_every_case_is_valid_lua_or_refused(self):
        for name, data in CASES:
            with self.subTest(case=name):
                conf, lua = self.case(name, data)
                r = self.run_twin(conf)
                text = read(lua)
                if r.returncode == 0:
                    self.assertNotEqual(text, OLD, "exit 0 but nothing written")
                    self.assertTrue(luac_ok(lua), f"{name}: written twin does not parse:\n{text[:300]}")
                else:
                    self.assertEqual(r.returncode, 1, r.stderr)
                    self.assertEqual(text, OLD, f"{name}: refused but the old twin changed")
                    self.assertIn("Lua twin not written", r.stderr)

    def test_expected_refusals(self):
        for name in ("v2rule", "blank", "unk", "anim1", "ws", "bezier", "effnum", "envnoval", "bindmods",
                     "nested", "block", "fsbad"):
            with self.subTest(case=name):
                conf, lua = self.case(name, dict(CASES)[name])
                self.assertEqual(self.run_twin(conf).returncode, 1)
                self.assertEqual(read(lua), OLD)

    def test_failures_are_logged(self):
        conf, _ = self.case("anim1", b"animation = windows\n")
        self.run_twin(conf)
        self.assertIn("anim1.conf", read(self.log))
        self.assertIn("Lua twin not written", read(self.log))

    def test_carriage_return_in_comment_stays_a_comment(self):
        conf, lua = self.case("commentcr", dict(CASES)["commentcr"])
        self.assertEqual(self.run_twin(conf).returncode, 0)
        text = read(lua)
        self.assertNotIn("\r", text)
        self.assertIn("-- x\\013hl.exec_cmd", text)

    def test_non_identifier_rule_keys_are_bracketed(self):
        conf, lua = self.case("ruledash", dict(CASES)["ruledash"])
        self.run_twin(conf)
        self.assertIn('["border-size"] = "2"', read(lua))

    def test_fullscreenstate(self):
        conf, lua = self.case("fsstate", dict(CASES)["fsstate"])
        self.assertEqual(self.run_twin(conf).returncode, 0)
        self.assertIn("HyprPort.fullscreen_state(0, 2)", read(lua))

    def test_disabled_and_outside_and_no_port(self):
        conf, lua = self.case("x", b"env = A,b\n")
        self.assertEqual(self.run_twin(conf, env=dict(self.env, HYPR_LUA_TWIN="0")).returncode, 0)
        self.assertEqual(read(lua), OLD)
        outside = os.path.join(self.tmp, "elsewhere.conf")
        with open(outside, "w") as f:
            f.write("env = A,b\n")
        self.assertEqual(self.run_twin(outside).returncode, 0)
        self.assertFalse(os.path.exists(os.path.join(self.hypr, "lua-port", "elsewhere.lua")))
        shutil.rmtree(os.path.join(self.hypr, "lua-port"))
        self.assertEqual(self.run_twin(conf).returncode, 0)
        self.assertFalse(os.path.exists(os.path.join(self.hypr, "lua-port")))

    def test_import_path_logs_too(self):
        # monitor-picker.py imports the module and calls write_twin directly
        conf, lua = self.case("ws", dict(CASES)["ws"])
        old = dict(os.environ)
        os.environ.update(HYPR_CONF_DIR=self.hypr, HYPR_LUA_TWIN_LOG=self.log)
        try:
            with self.assertRaises(hlc.ConvertError):
                twin.write_twin(conf)
        finally:
            os.environ.clear()
            os.environ.update(old)
        self.assertEqual(read(lua), OLD)
        self.assertIn("ws.conf", read(self.log))


class TestNoLuac(TwinSandbox):
    """Without luac or lua only lua_sanity runs, and it lets grammar errors through: an existing
    twin is then kept unless the new text is byte-identical to it."""

    def setUp(self):
        super().setUp()
        bare = os.path.join(self.tmp, "bin")  # a PATH with no luac and no lua
        os.makedirs(bare)
        self.bare = dict(self.env, PATH=bare)

    def test_sanity_misses_grammar_errors(self):
        for bad in ("a-b = 1", "f({ a = 1 b = 2 })", "x = = 1", "t = { = }"):
            self.assertIsNone(hlc.lua_sanity(bad), bad)

    @unittest.skipUnless(LUA, "no lua interpreter")
    def test_lua_parses_when_luac_is_missing(self):
        real = shutil.which
        try:
            hlc.shutil.which = lambda n: None if n.startswith("luac") else real(n)
            self.assertEqual(hlc.validate_lua("os.exit(3)"), "lua")  # parsed, never run
            for bad in ("a-b = 1", "f({ a = 1 b = 2 })", "x = = 1", "t = { = }"):
                with self.assertRaises(hlc.ConvertError):
                    hlc.validate_lua(bad)
        finally:
            hlc.shutil.which = real

    def test_existing_twin_kept_and_logged(self):
        conf, lua = self.case("x", b"env = A,b\n")
        r = self.run_twin(conf, env=self.bare)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(read(lua), OLD)
        self.assertIn("neither luac nor lua", r.stderr)
        self.assertIn("neither luac nor lua", read(self.log))

    def test_identical_and_new_twins(self):
        conf, lua = self.case("x", b"env = A,b\n")
        self.assertEqual(self.run_twin(conf).returncode, 0)  # written with luac/lua
        written = read(lua)
        self.assertEqual(self.run_twin(conf, env=self.bare).returncode, 0)  # identical: accepted
        self.assertEqual(read(lua), written)
        os.unlink(lua)
        self.assertEqual(self.run_twin(conf, env=self.bare).returncode, 0)  # none yet: written
        self.assertEqual(read(lua), written)

    def test_per_machine_files_pass_the_fallback(self):
        for rel in PER_MACHINE:
            conf = os.path.join(HYPR, rel + ".conf")
            if os.path.exists(conf):
                with self.subTest(rel=rel):
                    text = hlc.convert_text(hlc.read_conf(conf), rel + ".conf")
                    self.assertTrue(hlc.lua_sanity(text) is None, f"{rel} refused")


@unittest.skipUnless(LUA, "no lua interpreter")
class TestPrologueRuntime(unittest.TestCase):
    """The entry prologue's hl.window_rule wrapper and open-rule sync, run by a standalone lua
    against a recording stub of hl (no compositor)."""

    HARNESS = r'''
local calls, fail_rule = {}, false
local any
any = setmetatable({}, { __index = function() return any end, __call = function() return any end })
hl = setmetatable({
  window_rule = function(r)
    if fail_rule and r.name and r.name:find("^hyprport%-floating%-open%-") then error("boom", 0) end
    table.insert(calls, r) return { name = r.name }
  end,
  get_windows = function() return {} end, get_workspaces = function() return {} end,
  on = function() end, bind = function() end, config = function() end, dsp = any,
}, { __index = function() return any end })
dofile(arg[1])
local function synced(from)
  for i = from + 1, #calls do if calls[i].name == "hyprport-floating-open-1" then return true end end
  return false
end
local out = {}
local function check(name, ok) table.insert(out, (ok and "ok " or "FAIL ") .. name) end
for _ = 1, 3 do hl.window_rule({ name = "x", match = { class = "^foo$" }, float = true }) end
local n = 0 for _, p in ipairs(o.floating_apps.class) do if p == "^foo$" then n = n + 1 end end
check("class pattern once", n == 1)
for _ = 1, 3 do hl.window_rule({ match = { class = "^bar$" }, tag = "+t1" }) end
check("tagged pattern once", #o.floating_apps.tagged.t1 == 1)
hl.window_rule({ name = "r-off", enabled = false, match = { class = "a" } })
hl.window_rule({ name = "r-on", match = { class = "b" } })
hl.window_rule({ name = "r-one", enabled = 1, match = { class = "c" } })
check("rule_enabled false", HyprPort.rule_enabled["r-off"] == false)
check("rule_enabled default", HyprPort.rule_enabled["r-on"] == true)
check("rule_enabled non-boolean", HyprPort.rule_enabled["r-one"] == true)
HyprPort.workspace_modes["3"] = "floating"
fail_rule = true
local ok, err = pcall(o.floating_apps_changed)
check("sync error raised", not ok and err == "boom")
fail_rule = false
local before = #calls
o.floating_apps_changed()
check("sync works after an error", synced(before))
before = #calls
hl.window_rule({ match = { class = "^new$" }, float = true })
check("new float pattern resyncs", synced(before))
before = #calls
hl.window_rule({ match = { class = "^new$" }, float = true })
check("repeated pattern does not resync", not synced(before))
print(table.concat(out, "\n"))
'''

    def test_wrapper_and_sync(self):
        with tempfile.TemporaryDirectory(prefix="hypr-lua-prologue.") as d:
            prologue, harness = os.path.join(d, "prologue.lua"), os.path.join(d, "harness.lua")
            with open(prologue, "w") as f:
                f.write(hlc.ENTRY_PROLOGUE)
            with open(harness, "w") as f:
                f.write(self.HARNESS)
            env = dict(os.environ, HOME=d, OMARCHY_PATH=os.path.join(d, "no-omarchy"))
            r = subprocess.run([LUA, harness, prologue], capture_output=True, text=True, env=env, cwd=d)
            self.assertEqual(r.returncode, 0, r.stderr)
            lines = r.stdout.splitlines()
            self.assertEqual(len(lines), 9, r.stdout)
            self.assertEqual([x for x in lines if not x.startswith("ok ")], [])


class TestLiterals(unittest.TestCase):
    SAMPLES = ["plain", 'a"b', "a\\b", "]]", "x]]..os.exit()--", "line1\nline2", "tab\there", "cr\rend",
               "esc\x1b[0m", "del\x7fx", "\x01" + "23", "ünïcødé 日本語 😀", "it's", "$(rm -rf ~)", "\\", "end\\",
               "]=]", "a]"]

    def test_one_line(self):
        for s in self.SAMPLES:
            self.assertNotIn("\n", hlc.lstr(s))
            self.assertNotIn("\r", hlc.lstr(s))

    @unittest.skipUnless(LUA, "no lua interpreter")
    def test_round_trip(self):
        for s in self.SAMPLES + ["\udcff\udcfe"]:
            with self.subTest(s=s):
                code = "io.write(" + hlc.lstr(s) + ")"
                r = subprocess.run([LUA, "-e", code], capture_output=True)
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual(r.stdout, s.encode("utf-8", "surrogateescape"))

    def test_keys(self):
        self.assertEqual(hlc.lkey("float"), "float")
        self.assertEqual(hlc.lkey("border-size"), '["border-size"]')
        self.assertEqual(hlc.lkey("end"), '["end"]')

    def test_sanity_fallback(self):
        self.assertIsNone(hlc.lua_sanity('hl.env("A", "b\\"c")  -- x\nhl.bind("K", f({ a = [[x]] }))\n'))
        for bad in ('hl.env("A, "b")', 'hl.env("A", "b\n")', "f({)", "-- a\rb()", "x = [[ open", "--[[ open"):
            self.assertIsNotNone(hlc.lua_sanity(bad), bad)


class TestPortRegeneration(unittest.TestCase):
    """convert_port on a small hyprlang tree: the output folder is replaced as a whole, a failed run
    leaves the old port as it was, and a `source` the converter does not know is an error."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="hypr-lua-regen-test.")
        self.hypr = os.path.join(self.tmp, "hypr")
        self.out = os.path.join(self.hypr, "lua-port")
        os.makedirs(os.path.join(self.hypr, "conf.d"))
        for name in ("a", "b"):
            self.write(f"conf.d/{name}.conf", f"env = {name.upper()},1\n")
        for rel in hlc.port_order(self.hypr):
            if not os.path.exists(os.path.join(self.hypr, rel)):
                self.write(rel, "")
        self.write("hyprland.conf", f"source = {self.hypr}/conf.d/*.conf\n")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def write(self, rel, text):
        path = os.path.join(self.hypr, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)

    def snapshot(self, top):
        got = {}
        for root, _dirs, files in os.walk(top):
            for name in files:
                path = os.path.join(root, name)
                got[os.path.relpath(path, top)] = read(path)
        return got

    def leftovers(self):
        return [n for n in os.listdir(self.hypr) if n.startswith(".lua-port.")]

    def test_stale_module_removed_and_own_files_kept(self):
        hlc.convert_port(self.out, self.hypr)
        self.assertTrue(os.path.exists(os.path.join(self.out, "conf.d/b.lua")))
        with open(os.path.join(self.out, "conf.d/mine.lua"), "w") as f:
            f.write("-- written by hand\n")
        with open(os.path.join(self.out, "README"), "w") as f:
            f.write("notes\n")
        os.unlink(os.path.join(self.hypr, "conf.d/b.conf"))
        kept = []
        hlc.convert_port(self.out, self.hypr, kept=kept)
        self.assertFalse(os.path.exists(os.path.join(self.out, "conf.d/b.lua")), "stale module left")
        self.assertIn("hl.env(\"A\"", read(os.path.join(self.out, "conf.d/a.lua")))
        self.assertEqual(sorted(kept), ["README", "conf.d/mine.lua"])
        self.assertEqual(read(os.path.join(self.out, "conf.d/mine.lua")), "-- written by hand\n")
        self.assertNotIn('"conf.d/b"', read(os.path.join(self.out, "hyprland.lua")))
        self.assertEqual(self.leftovers(), [])

    def test_failed_write_leaves_old_port(self):
        hlc.convert_port(self.out, self.hypr)
        before = self.snapshot(self.out)
        self.write("conf.d/a.conf", "env = A,2\n")
        real, calls = hlc.write_text, []

        def failing(path, text):
            calls.append(path)
            if os.path.basename(path) == "hyprland.lua":  # the entry, written last, after conf.d/a.lua
                raise OSError(28, "No space left on device (simulated)")
            real(path, text)
        hlc.write_text = failing
        try:
            with self.assertRaises(OSError):
                hlc.convert_port(self.out, self.hypr)
        finally:
            hlc.write_text = real
        self.assertEqual(self.snapshot(self.out), before)
        self.assertEqual(self.leftovers(), [])
        hlc.convert_port(self.out, self.hypr)
        self.assertIn("hl.env(\"A\", \"2\")", read(os.path.join(self.out, "conf.d/a.lua")))

    def test_symlinked_out_stays_a_symlink(self):
        real_dir = os.path.join(self.tmp, "port-target")
        os.makedirs(real_dir)
        os.symlink(real_dir, self.out)
        hlc.convert_port(self.out, self.hypr)
        hlc.convert_port(self.out, self.hypr)
        self.assertTrue(os.path.islink(self.out))
        self.assertTrue(os.path.exists(os.path.join(real_dir, "hyprland.lua")))
        self.assertEqual([n for n in os.listdir(self.tmp) if n.startswith(".port-target.")], [])

    def test_source_outside_port_order_is_an_error(self):
        hlc.convert_port(self.out, self.hypr)
        before = self.snapshot(self.out)
        self.write("extra.conf", "env = X,1\n")
        self.write("hyprland.conf", f"source = {self.hypr}/conf.d/*.conf\nsource = {self.hypr}/extra.conf\n")
        r = subprocess.run([sys.executable, "-I", os.path.join(SCRIPTS, "hypr_lua_convert.py"),
                            "--src", self.hypr, self.out], capture_output=True, text=True, cwd=self.tmp)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("extra.conf", r.stderr)
        self.assertIn("port_order()", r.stderr)
        self.assertIn("nothing written", r.stderr)
        self.assertEqual(self.snapshot(self.out), before)


class TestPortIdentity(unittest.TestCase):
    """The twin of every per-machine file is byte-identical to the module in lua-port/."""

    @unittest.skipUnless(os.path.isdir(os.path.join(HYPR, "lua-port")), "no lua-port on this machine")
    def test_per_machine_twins_match_port(self):
        for rel in PER_MACHINE:
            conf = os.path.join(HYPR, rel + ".conf")
            lua = os.path.join(HYPR, "lua-port", rel + ".lua")
            if not (os.path.exists(conf) and os.path.exists(lua)):
                continue
            with self.subTest(rel=rel):
                got = hlc.convert_text(hlc.read_conf(conf), rel + ".conf")
                # no content in the failure message: these files hold per-machine names
                self.assertTrue(got == read(lua), f"{rel} differs")


if __name__ == "__main__":
    unittest.main()
