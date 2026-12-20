#!/usr/bin/env python3
"""Completeness check: the Lua port (facts from extract.lua) against the running 0.56.2 session.

Ground truth, read only:
  live/binds.json         hyprctl -j binds
  live/workspacerules.json hyprctl -j workspacerules
  live/monitors.json      hyprctl -j monitors
  live/animations.json    hyprctl -j animations
  live/devices.json       hyprctl -j devices
  hyprctl -j getoption X  for every option the port sets (queried here)
  /proc/<Hyprland>/environ for the env names the config sets (only those names are read)
Window rules, layer rules, device blocks and exec-once are not listable from a running 0.56.2, so they are
compared against an independent parse of the hyprlang sources (following `source` from hyprland.conf).

usage: lua_port_diff.py facts.json --live DIR [--stubs FILE]
  --live DIR    hyprctl -j snapshots (binds.json, workspacerules.json, monitors.json, animations.json, devices.json)
  --stubs FILE  0.57 hl.meta.lua (default $HYPR_LUA_STUBS, else /usr/share/hypr/stubs/hl.meta.lua)
facts.json comes from lua_port_extract.lua.
"""
import glob
import json
import os
import re
import subprocess
import sys
from collections import Counter, OrderedDict

FACTS = json.load(open(sys.argv[1]))
if "--live" not in sys.argv:
    sys.exit("usage: lua_port_diff.py facts.json --live DIR [--stubs FILE]")
LIVE = sys.argv[sys.argv.index("--live") + 1]
STUBS = (sys.argv[sys.argv.index("--stubs") + 1] if "--stubs" in sys.argv
         else os.environ.get("HYPR_LUA_STUBS") or "/usr/share/hypr/stubs/hl.meta.lua")
HOME = os.path.expanduser("~")
HYPR = os.path.join(HOME, ".config/hypr")

MODBITS = {"SHIFT": 1, "CAPS": 2, "CTRL": 4, "CONTROL": 4, "ALT": 8, "MOD1": 8, "MOD2": 16, "MOD3": 32,
           "SUPER": 64, "WIN": 64, "LOGO": 64, "MOD4": 64, "META": 64, "MOD5": 128}

report = []
counts = OrderedDict()


def out(s=""):
    report.append(s)


# ================================================================= binds
def live_bind_tuple(b):
    key = f"code:{b['keycode']}" if b["keycode"] else b["key"].lower()
    disp, arg = b["dispatcher"], " ".join(b["arg"].split())
    flags = tuple(k for k in ("locked", "mouse", "release", "repeat", "longPress", "non_consuming") if b[k])
    desc = b["description"] if b["has_description"] else None
    return (b["modmask"], key, flags, desc, disp, arg)


def lua_dsp_to_legacy(d, arg, opts, where):
    a = arg if isinstance(arg, dict) else {}
    if d == "exec_cmd":
        return "exec", arg
    if d == "window.close":
        return "killactive", ""
    if d == "layout":
        return "layoutmsg", arg
    if d == "window.pseudo":
        return "pseudo", ""
    if d == "window.float" and a.get("action") == "toggle":
        return "togglefloating", ""
    if d == "window.fullscreen" and set(a) <= {"mode"}:
        return "fullscreen", {"fullscreen": "0", "maximized": "1"}[a.get("mode", "fullscreen")]
    if d == "lua_expr" and isinstance(arg, str):
        m = re.fullmatch(r"HyprPort\.fullscreen_state\((\d), (\d)\)", arg)
        if m:
            return "fullscreenstate", f"{m.group(1)} {m.group(2)}"
    if d == "window.fullscreen_state":
        return "fullscreenstate", f"{a['internal']} {a['client']}"
    if d == "focus":
        if "direction" in a:
            return "movefocus", a["direction"]
        if "workspace" in a:
            return "workspace", str(a["workspace"])
        if "monitor" in a:
            return "focusmonitor", str(a["monitor"])
    if d == "window.move":
        if "workspace" in a:
            return ("movetoworkspacesilent" if a.get("follow") is False else "movetoworkspace"), str(a["workspace"])
        if a.get("out_of_group") is True:
            return "moveoutofgroup", ""
        if "into_group" in a:
            return "moveintogroup", a["into_group"]
    if d == "workspace.toggle_special":
        return "togglespecialworkspace", arg
    if d == "workspace.move" and set(a) == {"monitor"}:
        return "movecurrentworkspacetomonitor", a["monitor"]
    if d == "window.swap" and "direction" in a:
        return "swapwindow", a["direction"]
    if d == "window.cycle_next":
        return "cyclenext", "prev" if a.get("next") is False else ""
    if d == "window.bring_to_top":
        return "bringactivetotop", ""
    if d == "window.resize":
        if not a and opts.get("mouse"):
            return "mouse", "resizewindow"
        if a.get("relative") is True:
            fx = lambda v: str(int(v)) if float(v).is_integer() else str(v)
            return "resizeactive", f"{fx(a['x'])} {fx(a['y'])}"
    if d == "window.drag" and opts.get("mouse"):
        return "mouse", "movewindow"
    if d == "group.toggle":
        return "togglegroup", ""
    if d == "group.next":
        return "changegroupactive", "f"
    if d == "group.prev":
        return "changegroupactive", "b"
    if d == "group.active":
        return "changegroupactive", str(a["index"])
    return f"?{d}", json.dumps(arg, sort_keys=True)


HYPRQ_RE = re.compile(r"\bhyprq(\s+)(keyword|dispatch|--batch)\b")
HYPRQ_SEEN = []


def lua_bind_tuple(b):
    parts = [p.strip() for p in b["keys"].split("+")]
    mods, key = parts[:-1], parts[-1]
    mm = 0
    for m in mods:
        mm |= MODBITS[m.upper()]
    key = key if key.startswith("code:") else key.lower()
    o = b["opts"] if isinstance(b["opts"], dict) else {}
    flagmap = {"locked": "locked", "mouse": "mouse", "release": "release", "repeat": "repeating",
               "longPress": "long_press", "non_consuming": "non_consuming"}
    flags = tuple(k for k, lk in flagmap.items() if o.get(lk))
    disp, arg = lua_dsp_to_legacy(b["dsp"], b.get("arg"), o, b.get("at"))
    arg = " ".join(str(arg).split())
    if disp == "exec" and HYPRQ_RE.search(arg):
        # the port routes `hyprctl keyword|dispatch|--batch` through ~/.local/bin/hyprq, which passes the
        # request to hyprctl unchanged on a hyprlang session: compare as the hyprctl call it stands for
        HYPRQ_SEEN.append(arg)
        arg = HYPRQ_RE.sub(r"hyprctl\1\2", arg)
    return (mm, key, flags, o.get("description"), disp, arg)


live_binds = json.load(open(os.path.join(LIVE, "binds.json")))
L = [live_bind_tuple(b) for b in live_binds]
P = [lua_bind_tuple(b) for b in FACTS["binds"]]
cl, cp = Counter(L), Counter(P)
missing = cl - cp
extra = cp - cl
out("## Binds")
out(f"port exec binds that call hyprq (compared as the hyprctl call hyprq passes through on 0.56): {len(HYPRQ_SEEN)}")
out(f"live 0.56.2 binds: {len(L)}; port binds after its unbinds: {len(P)}; port unbind calls: {len(FACTS['unbinds'])}")
out(f"tuples compared: (modmask, key or keycode, flags, description, dispatcher, argument)")
out(f"missing from port: {sum(missing.values())}; extra in port: {sum(extra.values())}")
for t, n in missing.items():
    out(f"  MISSING x{n}: {t}")
for t, n in extra.items():
    out(f"  EXTRA   x{n}: {t}")
# per-key order of binds sharing one key (several actions on one chord run in registration order)
def by_key(ts):
    d = OrderedDict()
    for t in ts:
        d.setdefault((t[0], t[1]), []).append(t)
    return d
bl, bp = by_key(L), by_key(P)
order_diffs = [k for k in bl if len(bl[k]) > 1 and bl[k] != bp.get(k)]
out(f"chords with more than one bind: {sum(1 for k in bl if len(bl[k]) > 1)}; order differences: {len(order_diffs)}")
for k in order_diffs:
    out(f"  ORDER {k}: live {[t[4:] for t in bl[k]]} port {[t[4:] for t in bp.get(k, [])]}")
zero_unbinds = [u for u in FACTS["unbinds"] if u["removed"] == 0]
out(f"port unbinds that removed nothing: {len(zero_unbinds)}")
for u in zero_unbinds:
    out(f"  {u['keys']}  ({u['at']})")
counts["binds"] = (sum(missing.values()), sum(extra.values()), len(order_diffs))

# ================================================================= options
WEIGHTS = {"thin": 100, "ultralight": 200, "light": 300, "semilight": 350, "book": 380, "normal": 400, "medium": 500,
           "semibold": 600, "bold": 700, "ultrabold": 800, "heavy": 900, "ultraheavy": 1000}
RENAMED_BACK = {"input.touchpad.tap_to_click": "input:touchpad:tap-to-click"}


def color_argb(s):
    s = s.strip()
    m = re.fullmatch(r"rgba\(([0-9a-fA-F]{8})\)", s)
    if m:
        h = m.group(1)
        return int(h[6:8] + h[0:6], 16)
    m = re.fullmatch(r"rgb\(([0-9a-fA-F]{6})\)", s)
    if m:
        return int("ff" + m.group(1), 16)
    m = re.fullmatch(r"0x([0-9a-fA-F]{8})", s)
    if m:
        return int(m.group(1), 16)
    raise ValueError(s)


def port_option_repr(key, v):
    """what the live getoption for this value would look like (comparable form)"""
    if isinstance(v, dict) and "colors" in v:
        cols = " ".join(f"{color_argb(c):08x}" for c in v["colors"])
        return ("gradient", cols, float(v.get("angle", 0)))
    if isinstance(v, bool):
        return ("num", 1.0 if v else 0.0)
    if isinstance(v, (int, float)):
        return ("num", float(v))
    if isinstance(v, str):
        if key.endswith("font_weight_active") or key.endswith("font_weight_inactive"):
            return ("num", float(WEIGHTS[v.lower()]))
        if re.fullmatch(r"(rgba?\(.*\)|0x[0-9a-fA-F]{8})", v.strip()):
            return ("color", color_argb(v))
        return ("str", v)
    return ("?", repr(v))


def live_option_repr(j, want):
    if "int" in j:
        if want[0] == "color":
            return ("color", j["int"] & 0xFFFFFFFF)
        return ("num", float(j["int"]))
    if "float" in j:
        return ("num", round(float(j["float"]), 6))
    if "str" in j:
        return ("str", j["str"])
    if "custom" in j:
        c = j["custom"]
        if want[0] == "num":
            vals = {float(x) for x in c.split()}
            # css gaps print as "t r b l"; one number in the config sets all four
            return ("num", vals.pop()) if len(vals) == 1 else ("gaps", c)
        parts = c.split()
        ang = float(parts[-1][:-3]) if parts and parts[-1].endswith("deg") else 0.0
        cols = " ".join(p for p in parts if not p.endswith("deg"))
        if want[0] == "color":
            return ("color", int(cols.split()[0], 16)) if len(cols.split()) == 1 else ("gradient", cols, ang)
        return ("gradient", cols, ang)
    return ("?", json.dumps(j))


out()
out("## Options (hyprctl getoption on the live session for every option the port sets)")
opt_diffs = []
explained = []
for key in sorted(FACTS["config"]):
    v = FACTS["config"][key]["value"]
    live_key = RENAMED_BACK.get(key, re.sub(r":col:", ":col.", key.replace(".", ":")))
    try:
        j = json.loads(subprocess.run(["hyprctl", "-j", "getoption", live_key], capture_output=True, text=True, timeout=10).stdout)
    except Exception as e:
        opt_diffs.append((key, "query failed", str(e)))
        continue
    want = port_option_repr(key, v)
    have = live_option_repr(j, want)
    if want[0] == "num":
        want = ("num", round(want[1], 6))
    same = want == have
    if not same and want[0] == "color" and have[0] == "gradient" and len(have[1].split()) == 1:
        # 0.56 keeps a single-colour gradient's old angle; a single colour has no angle to show
        same = int(have[1], 16) == want[1]
        if same:
            explained.append(f"{key}: live {have}, port {want} (one colour, the angle left over from an earlier gradient has no effect)")
    if not same:
        opt_diffs.append((key, want, have))
out(f"options set by the port: {len(FACTS['config'])}; differing from live: {len(opt_diffs)}")
for d in opt_diffs:
    out(f"  DIFF {d[0]}: port {d[1]} live {d[2]}")
for e in explained:
    out(f"  same: {e}")
counts["options"] = len(opt_diffs)

# ================================================================= workspace rules
out()
out("## Workspace rules (hyprctl -j workspacerules)")
lw = json.load(open(os.path.join(LIVE, "workspacerules.json")))


def wr_norm_live(r):
    d = {"workspace": r["workspaceString"]}
    for k in ("monitor", "default", "persistent", "gapsIn", "gapsOut", "borderSize", "layout"):
        if k in r:
            d[k] = r[k]
    return tuple(sorted(d.items()))


def wr_norm_port(r):
    d = {"workspace": r["workspace"]}
    for k in ("monitor", "default", "persistent"):
        if k in r:
            d[k] = r[k]
    return tuple(sorted(d.items()))


a, b = [wr_norm_live(r) for r in lw], [wr_norm_port(r) for r in FACTS["workspace_rules"]]
mw, ew = Counter(a) - Counter(b), Counter(b) - Counter(a)
out(f"live rules: {len(a)}; port rules: {len(b)}; missing: {sum(mw.values())}; extra: {sum(ew.values())}; same order: {a == b}")
for t in mw:
    out(f"  MISSING {t}")
for t in ew:
    out(f"  EXTRA {t}")
counts["workspace_rules"] = sum(mw.values()) + sum(ew.values())

# ================================================================= monitors
out()
out("## Monitors (port monitor rules against hyprctl -j monitors)")
lm = {m["name"]: m for m in json.load(open(os.path.join(LIVE, "monitors.json")))}
mon_diffs = []
for name in FACTS["monitor_order"]:
    r = FACTS["monitors"][name]
    if name == "":
        out(f"  fallback rule (output \"\"): mode {r['mode']}, position {r['position']}, scale {r['scale']} (applies to no connected output)")
        continue
    m = lm.get(name)
    if not m:
        mon_diffs.append(f"{name}: rule in port, output not connected")
        continue
    mm = re.fullmatch(r"(\d+)x(\d+)@([\d.]+)", r["mode"])
    pm = re.fullmatch(r"(-?\d+)x(-?\d+)", r["position"])
    checks = [
        ("width", int(mm.group(1)), m["width"]), ("height", int(mm.group(2)), m["height"]),
        ("refresh", float(mm.group(3)), round(m["refreshRate"])), ("x", int(pm.group(1)), m["x"]),
        ("y", int(pm.group(2)), m["y"]), ("scale", float(r["scale"]), float(m["scale"])),
    ]
    bad = [(k, p, l) for k, p, l in checks if (abs(p - l) > 1.0 if k == "refresh" else p != l)]
    status = "same" if not bad else f"DIFF {bad}"
    if bad:
        mon_diffs.append(f"{name}: {bad}")
    out(f"  {name}: mode {r['mode']} position {r['position']} scale {r['scale']} -> live {m['width']}x{m['height']}@{m['refreshRate']:.3f} {m['x']}x{m['y']} scale {m['scale']}: {status}")
for n in lm:
    if n not in FACTS["monitors"]:
        mon_diffs.append(f"{n}: connected live, only the fallback rule would apply")
out(f"monitor differences: {len(mon_diffs)}")
for d in mon_diffs:
    out(f"  {d}")
counts["monitors"] = len(mon_diffs)

# ================================================================= animations and curves
out()
out("## Animations and curves (hyprctl -j animations)")
la = json.load(open(os.path.join(LIVE, "animations.json")))
live_anims = {x["name"]: x for x in la[0] if x["overridden"]}
live_curves = {x["name"]: (x["X0"], x["Y0"], x["X1"], x["Y1"]) for x in la[1]}
port_anims = OrderedDict()
for a_ in FACTS["animations"]:
    port_anims[a_["leaf"]] = a_
an_diffs = []
for leaf, pa in port_anims.items():
    lv = live_anims.get(leaf)
    if not lv:
        an_diffs.append(f"{leaf}: set in port, not overridden live")
        continue
    if not pa.get("enabled", True):
        if lv["enabled"]:
            an_diffs.append(f"{leaf}: port disabled, live enabled")
        continue
    want = (True, round(float(pa["speed"]), 4), pa.get("bezier"), pa.get("style", ""))
    have = (lv["enabled"], round(lv["speed"], 4), lv["bezier"], lv["style"])
    if want != have:
        an_diffs.append(f"{leaf}: port {want} live {have}")
for leaf, lv in live_anims.items():
    if leaf not in port_anims and leaf not in ("borderangle", "glowangle", "shadowangle"):
        an_diffs.append(f"{leaf}: overridden live {lv}, not set by the port")
port_curves = {c["name"]: tuple(float(x) for p in c["spec"]["points"] for x in p) for c in FACTS["curves"]}
for n, pts in port_curves.items():
    if n not in live_curves or tuple(round(x, 4) for x in live_curves[n]) != tuple(round(x, 4) for x in pts):
        an_diffs.append(f"curve {n}: port {pts} live {live_curves.get(n)}")
for n in live_curves:
    if n not in port_curves and n != "default":
        an_diffs.append(f"curve {n}: live only")
out(f"animation leaves set: {len(port_anims)}; curves: {len(port_curves)}; differences: {len(an_diffs)}")
for d in an_diffs:
    out(f"  {d}")
out("  (borderangle, glowangle, shadowangle show as overridden-and-disabled live by Hyprland's own defaults; the config sets none of them)")
counts["animations"] = len(an_diffs)

# ================================================================= independent hyprlang parse
TRUE = {"on", "true", "yes", "1"}
FALSE = {"off", "false", "no", "0"}
BOOL_KEYS = set("""float tile fullscreen maximize center pseudo no_initial_focus pin persistent_size allows_input dim_around
decorate focus_on_activate keep_aspect_ratio nearest_neighbor no_anim no_blur no_dim no_focus no_follow_mouse no_max_size
no_shadow no_glow no_wobble no_shortcuts_inhibit opaque force_rgbx sync_fullscreen immediate xray render_unfocused
no_screen_share no_vrr no_auto_hdr stay_focused confine_pointer no_xdg_drags blur blur_popups xwayland""".split())


def norm_val(key, v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return f"{float(v):g}"
    s = str(v).strip()
    if key in BOOL_KEYS and s.lower() in TRUE | FALSE:
        return "true" if s.lower() in TRUE else "false"
    if re.fullmatch(r"-?\d+(\.\d+)?", s):
        return f"{float(s):g}"
    return s


def conf_walk():
    """yield (file, lineno, keyword, value, block_items or None) in effective source order"""
    seen = []

    def strip(line):
        o, i = [], 0
        while i < len(line):
            if line[i] == "#":
                if line[i + 1:i + 2] == "#":
                    o.append("#"); i += 2; continue
                break
            o.append(line[i]); i += 1
        return "".join(o).strip()

    def walk(path):
        seen.append(path)
        stack = []
        for n, raw in enumerate(open(path), 1):
            s = strip(raw.rstrip("\n"))
            if not s:
                continue
            if s.endswith("{"):
                stack.append((s[:-1].strip(), [], n))
                continue
            if s == "}":
                name, items, ln = stack.pop()
                if not stack:
                    yield (path, ln, name + "{}", None, items)
                else:
                    stack[-1][1].append((name + "{}", items))
                continue
            k, _, v = s.partition("=")
            k, v = k.strip(), v.strip()
            if stack:
                stack[-1][1].append((k, v))
                continue
            if k == "source":
                pat = os.path.expanduser(v)
                for f in sorted(glob.glob(pat)):
                    yield from walk(f)
                continue
            yield (path, n, k, v, None)

    yield from walk(os.path.join(HYPR, "hyprland.conf"))


VARS = {}


def subst(v):
    for k in sorted(VARS, key=len, reverse=True):
        v = v.replace("$" + k, VARS[k])
    return v


conf_wr, conf_lr, conf_exec, conf_env, conf_dev, conf_opts = [], [], [], [], [], []
for path, n, k, v, items in conf_walk():
    if v is not None:
        v = subst(v)
    if k.startswith("$"):
        VARS[k[1:]] = v
    elif k == "windowrule" or k == "layerrule":
        m, e = {}, {}
        for it in v.split(","):
            it = it.strip()
            kk, _, vv = it.partition(" ")
            if kk.startswith("match:"):
                m[kk[6:]] = norm_val(kk[6:], vv)
            else:
                e[kk] = norm_val(kk, vv)
        (conf_wr if k == "windowrule" else conf_lr).append((tuple(sorted(m.items())), tuple(sorted(e.items())), f"{path}:{n}"))
    elif k == "windowrule{}":
        m, e = {}, {}
        for kk, vv in items:
            if kk.startswith("match:"):
                m[kk[6:]] = norm_val(kk[6:], vv)
            elif kk != "name":
                e[kk] = norm_val(kk, vv)
        conf_wr.append((tuple(sorted(m.items())), tuple(sorted(e.items())), f"{path}:{n}"))
    elif k == "exec-once":
        conf_exec.append(v)
    elif k == "env":
        a_, _, b_ = v.partition(",")
        conf_env.append((a_.strip(), b_.strip()))
    elif k == "device{}":
        conf_dev.append(tuple(sorted((kk, norm_val(kk, vv)) for kk, vv in items)))
    elif k.endswith("{}") and k not in ("windowrule{}", "layerrule{}"):
        def opts(prefix, its):
            for kk, vv in its:
                if kk.endswith("{}"):
                    opts(prefix + "." + kk[:-2], vv)
                elif not (prefix == "animations" and kk in ("bezier", "animation")):
                    conf_opts.append((prefix + "." + kk, f"{path}:{n}"))
        opts(k[:-2], items)


def port_rule(r):
    m = tuple(sorted((k, norm_val(k, v)) for k, v in r["match"].items()))
    e = tuple(sorted((k, norm_val(k, v)) for k, v in r.items() if k not in ("match", "name", "at", "enabled")))
    return (m, e)


def ordered_compare(title, conf, port, label):
    out()
    out(f"## {title}")
    c = [x[:2] for x in conf]
    p = port
    mc, mp = Counter(c) - Counter(p), Counter(p) - Counter(c)
    out(f"hyprlang ({label}): {len(c)}; port: {len(p)}; missing: {sum(mc.values())}; extra: {sum(mp.values())}; same order: {c == p}")
    for t in mc:
        out(f"  MISSING {t}")
    for t in mp:
        out(f"  EXTRA {t}")
    if not mc and not mp and c != p:
        for i, (x, y) in enumerate(zip(c, p)):
            if x != y:
                out(f"  first order difference at #{i}: hyprlang {x} port {y}")
                break
    return sum(mc.values()) + sum(mp.values()) + (0 if c == p else 1)


counts["window_rules"] = ordered_compare("Window rules (against the hyprlang sources; not listable from 0.56.2)", conf_wr,
                                         [port_rule(r) for r in FACTS["window_rules"]], "effective, in source order")
counts["layer_rules"] = ordered_compare("Layer rules (against the hyprlang sources)", conf_lr,
                                        [port_rule(r) for r in FACTS["layer_rules"]], "effective, in source order")

out()
out("## Options coverage")
RENAMED = {"input.touchpad.tap-to-click": "input.touchpad.tap_to_click"}
miss = sorted({(RENAMED.get(k, k), w) for k, w in conf_opts if RENAMED.get(k, k) not in FACTS["config"]})
out(f"option assignments in the hyprlang sources: {len(conf_opts)} ({len({k for k, _ in conf_opts})} distinct); not set by the port: {len(miss)}")
for k, w in miss:
    out(f"  MISSING {k} ({w})")
counts["options_coverage"] = len(miss)
stub = STUBS
allkeys = sorted({m.group(1) for m in re.finditer(r"---@field \['([a-z0-9_.]+)'\]", open(stub).read())})
live_set = []
for key in allkeys:
    lk = RENAMED_BACK.get(key, re.sub(r":col:", ":col.", key.replace(".", ":")))
    r = subprocess.run(["hyprctl", "-j", "getoption", lk], capture_output=True, text=True, timeout=10).stdout
    try:
        j = json.loads(r)
    except Exception:
        continue
    if j.get("set") and key not in FACTS["config"]:
        live_set.append((key, {x: j[x] for x in j if x not in ("option", "set")}))
out(f"0.57 option names probed on the live 0.56.2 session: {len(allkeys)}; set live but not by the port: {len(live_set)}")
for k, v in live_set:
    out(f"  LIVE-ONLY {k} = {v}")
counts["options_live_only"] = len(live_set)

out()
out("## Devices (hl.device against the hyprlang device blocks; live presence from hyprctl -j devices)")
pdev = [tuple(sorted((k, norm_val(k, v)) for k, v in d.items())) for d in FACTS["devices"]]
md, ed = Counter(conf_dev) - Counter(pdev), Counter(pdev) - Counter(conf_dev)
out(f"hyprlang device blocks: {len(conf_dev)}; port: {len(pdev)}; missing: {sum(md.values())}; extra: {sum(ed.values())}")
for t in md:
    out(f"  MISSING {t}")
for t in ed:
    out(f"  EXTRA {t}")
ld = json.load(open(os.path.join(LIVE, "devices.json")))
live_names = set()
for cat, lst in ld.items():
    if isinstance(lst, list):
        for d in lst:
            if isinstance(d, dict) and "name" in d:
                live_names.add(d["name"])
for d in FACTS["devices"]:
    out(f"  {d['name']}: {'connected now' if d['name'] in live_names else 'not connected on this machine'}")
counts["devices"] = sum(md.values()) + sum(ed.values())

out()
out("## Autostart (exec-once, in order)")
same = conf_exec == FACTS["autostart"]
out(f"hyprlang exec-once: {len(conf_exec)}; port start-hook commands: {len(FACTS['autostart'])}; identical and in order: {same}")
if not same:
    for i, (x, y) in enumerate(zip(conf_exec, FACTS["autostart"])):
        if x != y:
            out(f"  #{i}: hyprlang {x!r} port {y!r}")
out(f"events the port subscribes to: {Counter(FACTS['events'])}")
out(f"hl.exec_cmd calls at parse time (would run under --verify-config): {sum(1 for e in FACTS['errors'] if 'parse time' in e)}")
counts["autostart"] = 0 if same else 1

out()
out("## Environment")
penv = [tuple(e) for e in FACTS["env"]]
out(f"hyprlang env lines: {len(conf_env)}; port hl.env calls: {len(penv)}; identical and in order: {conf_env == penv}")
# /proc/<Hyprland>/environ only shows the block Hyprland was started with, not what the config setenv()s,
# so read a direct child that Hyprland spawned at startup (exec-once hyprsunset).
hpid = subprocess.run(["pgrep", "-u", str(os.getuid()), "-x", "Hyprland"], capture_output=True, text=True).stdout.split()[0]
pid = subprocess.run(["pgrep", "-P", hpid, "-x", "hyprsunset"], capture_output=True, text=True).stdout.split()
names = {k for k, _ in penv}
live_env = {}
if pid:
    out(f"(environment read from hyprsunset, pid {pid[0]}, a direct exec-once child of Hyprland pid {hpid}; only the {len(names)} names the config sets)")
    raw = open(f"/proc/{pid[0]}/environ", "rb").read().split(b"\0")
    for item in raw:
        k, _, v = item.decode(errors="replace").partition("=")
        if k in names:
            live_env[k] = v
final = {}
for k, v in penv:
    final[k] = v
env_d = [(k, v, live_env.get(k)) for k, v in final.items() if live_env.get(k) != v]
out(f"final values compared with the running Hyprland's environment: {len(final)}; differing: {len(env_d)}")
for d in env_d:
    out(f"  DIFF {d[0]}: port {d[1]!r} live {d[2]!r}")
counts["env"] = len(env_d) + (0 if conf_env == penv else 1)
tenv = FACTS.get("theme_env", [])
out(f"theme env from ~/.local/state/omarchy/current/theme/gum_env.lua (Omarchy 4.6.1, intended addition, not compared): {len(tenv)} hl.env calls")

out()
out("## Other")
out(f"gestures in port: {len(FACTS['gestures'])} (hyprlang: none, the only gesture line is commented out)")
out(f"mock-run errors: {FACTS['errors']}")
out(f"modules loaded by the mock run: {len(FACTS['loaded'])}")

out()
out("## Summary")
for k, v in counts.items():
    out(f"  {k}: {v}")
print("\n".join(report))
