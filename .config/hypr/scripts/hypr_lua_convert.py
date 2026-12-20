#!/usr/bin/env python3
"""hyprlang -> Hyprland 0.57 Lua converter for the Lua port in ~/.config/hypr/lua-port/.

One module for both users:
  * the whole port: every file hyprland.conf sources becomes a .lua module at the same relative path
    under OUT, and hyprland.conf itself becomes the entry file hyprland.lua (prologue + body);
  * hypr_lua_twin.py, which rewrites the Lua twin of one per-machine file (monitors.conf, conf.d/*.conf,
    *-windows.conf) whenever a script rewrites the .conf. It uses convert_text(), the same code that
    generated the port, so the twin is byte-identical to what a full regeneration would write.

  hypr_lua_convert.py [--stubs FILE] [--src DIR] [--notes FILE] OUT_DIR

  --stubs FILE  0.57 hl.meta.lua (option types, needed for option blocks); default $HYPR_LUA_STUBS,
                else /usr/share/hypr/stubs/hl.meta.lua. Use the 0.57 stubs: the 0.56 ones name
                options differently.
  --src DIR     the hyprlang tree (default ~/.config/hypr)
  --notes FILE  write the conversion notes (renamed options, clamped values, ...) there

Reads only from --src. Writes OUT_DIR (and --notes). Every module is checked with luac -p (or the
built-in sanity check when luac is absent) before anything is written; a module that does not parse
is an error, and so is a `source =` of a file that port_order() does not list.

OUT_DIR is replaced as a whole: the modules are written into a new folder beside it (.NAME.new-*),
which is then swapped in with one atomic rename (renameat2 RENAME_EXCHANGE), so a crash at any point
leaves either the old port or the new one, never a mix. Modules of an earlier run whose .conf is gone
go with the old folder. Files in OUT_DIR that the converter did not generate (no "-- Ported from"
header) are carried over and listed on stderr. OUT_DIR may be a symlink; its target is replaced.

Lua literals: every string is a double-quoted literal with \\, ", control bytes and undecodable bytes
escaped, so nothing taken from a .conf can end a literal, a comment or a line early.
"""
import ctypes
import errno
import glob
import math
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile

HOME = os.path.expanduser("~")


class ConvertError(ValueError):
    pass


# ---------------------------------------------------------------- Lua literals
def lstr(s):
    """A double-quoted Lua string literal for s. Backslash, quote and every control byte are escaped
    (\\n, \\r, \\t, else \\ddd with three digits); a byte that was not valid UTF-8 (read with
    surrogateescape) is written back as its \\ddd escape. The result is always one line."""
    out = []
    for ch in str(s):
        o = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif o < 0x20 or o == 0x7F:
            out.append("\\%03d" % o)
        elif 0xDC80 <= o <= 0xDCFF:
            out.append("\\%03d" % (o - 0xDC00))
        else:
            out.append(ch)
    return '"' + "".join(out) + '"'


LUA_KEYWORDS = set("""and break do else elseif end false for function goto if in local nil not or repeat return
then true until while""".split())


def lkey(k):
    """A table key: bare when it is a Lua identifier, else ["..."]."""
    if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", k) and k not in LUA_KEYWORDS:
        return k
    return "[" + lstr(k) + "]"


def lcomment(s):
    """Text for a -- line comment: a carriage return would end the comment in Lua and turn the rest of
    the line into code, so it and the other control bytes are shown escaped instead."""
    out = []
    for ch in str(s):
        o = ord(ch)
        if ch == "\t":
            out.append(ch)
        elif o < 0x20 or o == 0x7F:
            out.append("\\%03d" % o)
        elif 0xDC80 <= o <= 0xDCFF:
            out.append("\\%03d" % (o - 0xDC00))
        else:
            out.append(ch)
    return "".join(out)


def lnum(s):
    s = str(s).strip()
    if re.fullmatch(r"-?\d+", s):
        return str(int(s))
    try:
        f = float(s)
    except ValueError:
        raise ConvertError(f"not a number: {s!r}") from None
    if not math.isfinite(f):
        raise ConvertError(f"not a finite number: {s!r}")
    return repr(f)


HL_TRUE = ("true", "on", "yes")
HL_FALSE = ("false", "off", "no")


def lbool(s, ctx=""):
    v = s.strip().lower()
    if v.startswith(HL_TRUE) or v == "1":
        return "true"
    if v.startswith(HL_FALSE) or v == "0":
        return "false"
    raise ConvertError(f"{ctx}: not a bool: {s!r}")


def strip_comment(line):
    """hyprlang: '#' starts a comment, '##' is a literal '#'."""
    out = []
    i = 0
    comment = None
    while i < len(line):
        c = line[i]
        if c == "#":
            if i + 1 < len(line) and line[i + 1] == "#":
                out.append("#")
                i += 2
                continue
            comment = line[i + 1:].strip()
            break
        out.append(c)
        i += 1
    return "".join(out).rstrip(), comment


def fields(v, n, ctx, what):
    """Split v on commas into at least n stripped fields, or fail with a ConvertError."""
    parts = [p.strip() for p in v.split(",")]
    if len(parts) < n:
        raise ConvertError(f"{ctx}: {what} needs {n} comma-separated fields, got {v!r}")
    return parts


# ---------------------------------------------------------------- option types (0.57 stubs)
STUBS_DEFAULT = "/usr/share/hypr/stubs/hl.meta.lua"
_stubs_path = None
_opt_types = None


def set_stubs(path):
    global _stubs_path, _opt_types
    _stubs_path, _opt_types = path, None


def opt_types():
    global _opt_types
    if _opt_types is None:
        path = _stubs_path or os.environ.get("HYPR_LUA_STUBS") or STUBS_DEFAULT
        try:
            text = open(path, encoding="utf-8").read()
        except OSError as e:
            raise ConvertError(f"option blocks need the 0.57 hl.meta.lua stubs: {e}") from None
        _opt_types = {}
        for line in text.split("\n"):
            m = re.match(r"---@field \['([a-z0-9_.]+)'\] (.+)$", line.strip())
            if m:
                _opt_types[m.group(1)] = m.group(2)
    return _opt_types


# options renamed between the 0.56 hyprlang names and the 0.57 Lua names
OPT_RENAMES = {
    "input.touchpad.tap-to-click": "input.touchpad.tap_to_click",
}
# values 0.57 rejects that 0.56 accepted: (option, value) -> (new value, note)
OPT_CLAMPS = {
    ("input.repeat_rate", "300"): ("200", "0.57 caps input.repeat_rate at 200 (0.56 accepted 300)"),
}

WR_BOOL = set("""float tile fullscreen maximize center pseudo no_initial_focus pin persistent_size allows_input
dim_around decorate focus_on_activate keep_aspect_ratio nearest_neighbor no_anim no_blur no_dim no_focus
no_follow_mouse no_max_size no_shadow no_glow no_wobble no_shortcuts_inhibit opaque force_rgbx sync_fullscreen
immediate xray render_unfocused no_screen_share no_vrr no_auto_hdr stay_focused confine_pointer no_xdg_drags""".split())
WR_INT = {"no_close_for", "rounding", "border_size"}
WR_FLOAT = {"scrolling_width", "rounding_power", "scroll_mouse", "scroll_touchpad"}
LR_BOOL = {"no_anim", "blur", "blur_popups", "dim_around", "xray", "no_screen_share"}
LR_INT = {"order", "above_lock"}
LR_FLOAT = {"ignore_alpha"}
MATCH_BOOL = {"float", "xwayland", "fullscreen", "pin", "focus", "group", "modal"}
DEVICE_STR = {"accel_profile", "kb_file", "kb_layout", "kb_variant", "kb_options", "kb_rules", "kb_model",
              "tap_button_map", "scroll_method", "scroll_points", "output", "tags"}
DEVICE_BOOL = {"natural_scroll", "numlock_by_default", "resolve_binds_by_sym", "disable_while_typing",
               "clickfinger_behavior", "middle_button_emulation", "tap_to_click", "tap_and_drag", "left_handed",
               "scroll_button_lock", "enabled", "absolute_region_position", "relative_input", "flip_x", "flip_y",
               "keybinds", "release_pressed_on_close"}
DEVICE_FLOAT = {"sensitivity", "scroll_factor"}

MOD_ORDER = ["SUPER", "MOD3", "CTRL", "ALT", "SHIFT"]
MOD_ALIASES = {"CONTROL": "CTRL", "WIN": "SUPER", "LOGO": "SUPER", "MOD4": "SUPER", "META": "SUPER", "MOD1": "ALT"}


def _no_note(ctx, msg):
    pass


def gradient(val):
    parts = val.split()
    cols = [p for p in parts if not p.endswith("deg")]
    ang = [p for p in parts if p.endswith("deg")]
    if len(cols) == 1 and not ang:
        return lstr(cols[0])
    s = "{ colors = { " + ", ".join(lstr(c) for c in cols) + " }"
    if ang:
        s += ", angle = " + lnum(ang[0][:-3])
    return s + " }"


def option_value(key, val, ctx, note):
    """-> (Lua value, trailing comment or None)"""
    t = opt_types().get(key)
    if t is None:
        raise ConvertError(f"{ctx}: unknown 0.57 option {key}")
    if (key, val) in OPT_CLAMPS:
        nv, msg = OPT_CLAMPS[(key, val)]
        note(ctx, msg)
        return lnum(nv), "was " + val + " in hyprlang; " + msg
    if t == "boolean":
        return lbool(val, ctx), None
    if t.startswith("integer"):
        if "|string" in t and not re.fullmatch(r"-?\d+", val.strip()):
            return lstr(val), None
        if val.strip().lower() in HL_TRUE + HL_FALSE:
            return lbool(val, ctx), None
        return lnum(val), None
    if t.startswith("number"):
        if val.strip().lower() in HL_TRUE + HL_FALSE:
            return lbool(val, ctx), None
        return lnum(val), None
    if "HL.Gradient" in t:
        return gradient(val), None
    return lstr(val), None


# ---------------------------------------------------------------- dispatchers
HYPRQ_RE = re.compile(r"\bhyprctl(\s+)(keyword|dispatch|--batch)\b")


def hyprq_cmd(cmd, ctx, note):
    """`hyprctl keyword|dispatch|--batch` inside a command line -> ~/.local/bin/hyprq, which passes the
    request through unchanged on a hyprlang session and translates it to Lua on a Lua session."""
    new = HYPRQ_RE.sub(r"hyprq\1\2", cmd)
    if new != cmd:
        note(ctx, "hyprctl keyword/dispatch in a command routed through hyprq")
    return new


def dispatcher(name, arg, ctx, note=_no_note):
    a = arg.strip()
    if name == "exec":
        return f"hl.dsp.exec_cmd({lstr(hyprq_cmd(a, ctx, note))})"
    if name == "killactive":
        return "hl.dsp.window.close()"
    if name == "layoutmsg":
        return f"hl.dsp.layout({lstr(a)})"
    if name == "pseudo":
        return "hl.dsp.window.pseudo()"
    if name == "togglefloating":
        return 'hl.dsp.window.float({ action = "toggle" })'
    if name == "fullscreen":
        mode = "maximized" if a.split()[:1] == ["1"] else "fullscreen"
        return f'hl.dsp.window.fullscreen({{ mode = "{mode}" }})'
    if name == "fullscreenstate":
        w = a.split()
        if len(w) < 2 or not all(re.fullmatch(r"[0-3]", x) for x in w[:2]):
            raise ConvertError(f"{ctx}: fullscreenstate needs two modes 0-3, got {a!r}")
        # 0.56 set the state, or cleared it when the window was in it already; hl.dsp's toggle differs
        # from a window whose client mode is already the wanted one (see HyprPort.fullscreen_state)
        return f"HyprPort.fullscreen_state({int(w[0])}, {int(w[1])})"
    if name == "movefocus":
        return f"hl.dsp.focus({{ direction = {lstr(a)} }})"
    if name == "workspace":
        return f"hl.dsp.focus({{ workspace = {lstr(a)} }})"
    if name == "movetoworkspace":
        return f"hl.dsp.window.move({{ workspace = {lstr(a)} }})"
    if name == "movetoworkspacesilent":
        return f"hl.dsp.window.move({{ workspace = {lstr(a)}, follow = false }})"
    if name == "togglespecialworkspace":
        return f"hl.dsp.workspace.toggle_special({lstr(a)})"
    if name == "movecurrentworkspacetomonitor":
        return f"hl.dsp.workspace.move({{ monitor = {lstr(a)} }})"
    if name == "swapwindow":
        return f"hl.dsp.window.swap({{ direction = {lstr(a)} }})"
    if name == "cyclenext":
        if a in ("prev", "p", "last", "l"):
            return "hl.dsp.window.cycle_next({ next = false })"
        if a:
            raise ConvertError(f"{ctx}: cyclenext {a}")
        return "hl.dsp.window.cycle_next()"
    if name == "bringactivetotop":
        return "hl.dsp.window.bring_to_top()"
    if name == "focusmonitor":
        return f"hl.dsp.focus({{ monitor = {lstr(a)} }})"
    if name == "resizeactive":
        xy = a.split()
        if len(xy) != 2:
            raise ConvertError(f"{ctx}: resizeactive needs X Y, got {a!r}")
        return f"hl.dsp.window.resize({{ x = {lnum(xy[0])}, y = {lnum(xy[1])}, relative = true }})"
    if name == "movewindow" and a == "":
        return "hl.dsp.window.drag()"
    if name == "resizewindow" and a == "":
        return "hl.dsp.window.resize()"
    if name == "togglegroup":
        return "hl.dsp.group.toggle()"
    if name == "moveoutofgroup":
        return "hl.dsp.window.move({ out_of_group = true })"
    if name == "moveintogroup":
        return f"hl.dsp.window.move({{ into_group = {lstr(a)} }})"
    if name == "changegroupactive":
        if a in ("f", "forward", ""):
            return "hl.dsp.group.next()"
        if a in ("b", "prev"):
            return "hl.dsp.group.prev()"
        if not re.fullmatch(r"\d+", a):
            raise ConvertError(f"{ctx}: changegroupactive {a!r}")
        return f"hl.dsp.group.active({{ index = {int(a)} }})"
    if name == "sendshortcut":
        parts = fields(a, 2, ctx, "sendshortcut")
        mods, key = parts[0], parts[1]
        # the window argument "activewindow" is the default target, so it is left out
        return f"hl.dsp.send_shortcut({{ mods = {lstr(mods)}, key = {lstr(key)} }})"
    raise ConvertError(f"{ctx}: no translation for dispatcher {name} {a!r}")


def keystring(mods, key, ctx=""):
    ms = [m for m in re.split(r"[\s_]+", mods.strip().upper()) if m]
    ms = [MOD_ALIASES.get(m, m) for m in ms]
    for m in ms:
        if m not in MOD_ORDER:
            raise ConvertError(f"{ctx}: unknown modifier {m}")
    ms = sorted(set(ms), key=MOD_ORDER.index)
    if not key.strip():
        raise ConvertError(f"{ctx}: bind without a key")
    return " + ".join(ms + [key.strip()])


BIND_FLAGS = {"e": "repeating", "l": "locked", "r": "release", "m": "mouse", "n": "non_consuming",
              "t": "transparent", "i": "ignore_mods", "o": "long_press", "s": None, "p": "dont_inhibit"}


def convert_bind(kw, val, ctx, note=_no_note):
    flags = kw[4:]
    has_desc = "d" in flags
    nparts = 4 if has_desc else 3
    parts = [p.strip() for p in val.split(",", nparts)]
    while len(parts) < nparts + 1:
        parts.append("")
    mods, key = parts[0], parts[1]
    if has_desc:
        desc, disp, arg = parts[2], parts[3], parts[4]
    else:
        desc, disp, arg = None, parts[2], parts[3]
    opts = []
    for f in flags:
        if f == "d":
            continue
        if BIND_FLAGS.get(f) is None:
            raise ConvertError(f"{ctx}: bind flag {f}")
        opts.append(f"{BIND_FLAGS[f]} = true")
    if desc is not None:
        opts.append(f"description = {lstr(desc)}")
    ks = keystring(mods, key, ctx)
    if "m" in flags and disp in ("movewindow", "resizewindow"):
        arg = ""
    d = dispatcher(disp, arg, ctx, note)
    o = (", { " + ", ".join(opts) + " }") if opts else ""
    return f"hl.bind({lstr(ks)}, {d}{o})"


def convert_unbind(val, ctx):
    parts = val.split(",", 1)
    if len(parts) < 2:
        raise ConvertError(f"{ctx}: unbind needs MODS, KEY, got {val!r}")
    return f"hl.unbind({lstr(keystring(parts[0].strip(), parts[1].strip(), ctx))})"


# ---------------------------------------------------------------- rules
def rule_effect(name, val, kind, ctx):
    v = val.strip()
    if kind == "window":
        if name in WR_BOOL:
            return lbool(v, ctx)
        if name in WR_INT or name in WR_FLOAT:
            return lnum(v)
        return lstr(v)
    if name in LR_BOOL:
        return lbool(v, ctx)
    if name in LR_INT or name in LR_FLOAT:
        return lnum(v)
    return lstr(v)


def match_value(prop, v, ctx):
    if prop in MATCH_BOOL:
        return lbool(v, ctx)
    return lstr(v)


def render_rule(kind, name, matches, effects):
    fn = "hl.window_rule" if kind == "window" else "hl.layer_rule"
    items = []
    if name:
        items.append(f"name = {lstr(name)}")
    items.append("match = { " + ", ".join(f"{lkey(k)} = {v}" for k, v in matches) + " }")
    items += [f"{lkey(k)} = {v}" for k, v in effects]
    one = fn + "({ " + ", ".join(items) + " })"
    if len(one) <= 140:
        return one
    return fn + "({\n" + "".join(f"  {i},\n" for i in items) + "})"


def convert_inline_rule(kind, val, ctx):
    matches, effects = [], []
    for item in val.split(","):
        item = item.strip()
        if not item:
            continue
        k, _, v = item.partition(" ")
        if k.startswith("match:"):
            p = k[6:]
            matches.append((p, match_value(p, v, ctx)))
        else:
            effects.append((k, rule_effect(k, v, kind, ctx)))
    return render_rule(kind, None, matches, effects)


# ---------------------------------------------------------------- monitors, workspaces, animations
def convert_monitor(v, ctx):
    parts = [p.strip() for p in v.split(",")]
    out = parts[0]
    if not out and len(parts) < 2:
        raise ConvertError(f"{ctx}: monitor needs NAME, MODE, POSITION, SCALE")
    if len(parts) == 2 and parts[1] in ("disable", "disabled"):
        return f"hl.monitor({{ output = {lstr(out)}, disabled = true }})"
    if len(parts) < 4:
        raise ConvertError(f"{ctx}: monitor needs NAME, MODE, POSITION, SCALE")
    mode, pos, scale = parts[1:4]
    sc = lnum(scale) if re.fullmatch(r"[\d.]+", scale) else lstr(scale)
    s = f"hl.monitor({{ output = {lstr(out)}, mode = {lstr(mode)}, position = {lstr(pos)}, scale = {sc}"
    extras = parts[4:]
    if len(extras) % 2:
        raise ConvertError(f"{ctx}: monitor extra {extras[-1]!r} has no value")
    for k, val in zip(extras[0::2], extras[1::2]):
        if k in ("transform", "bitdepth", "vrr"):
            if not re.fullmatch(r"\d+", val):
                raise ConvertError(f"{ctx}: monitor {k} must be an integer")
            s += f", {k} = {int(val)}"
        elif k in ("mirror", "cm", "icc"):
            s += f", {k} = {lstr(val)}"
        else:
            raise ConvertError(f"{ctx}: monitor extra {k!r} is not handled")
    return s + " })"


def convert_workspace(v, ctx):
    parts = [p.strip() for p in v.split(",")]
    if not parts[0]:
        raise ConvertError(f"{ctx}: workspace rule without a workspace")
    items = [f"workspace = {lstr(parts[0])}"]
    for p in parts[1:]:
        if not p:
            continue
        k, _, val = p.partition(":")
        if k == "monitor":
            items.append(f"monitor = {lstr(val)}")
        elif k in ("default", "persistent"):
            items.append(f"{k} = {lbool(val, ctx)}")
        else:
            raise ConvertError(f"{ctx}: workspace rule field {k}")
    return "hl.workspace_rule({ " + ", ".join(items) + " })"


def convert_animation(v, ctx):
    parts = fields(v, 2, ctx, "animation")
    leaf, en = parts[0], parts[1]
    if en == "0":
        return f"hl.animation({{ leaf = {lstr(leaf)}, enabled = false }})"
    if len(parts) < 4:
        raise ConvertError(f"{ctx}: animation needs NAME, 0 or NAME, 1, SPEED, CURVE[, STYLE], got {v!r}")
    speed, curve = parts[2], parts[3]
    s = f"hl.animation({{ leaf = {lstr(leaf)}, enabled = true, speed = {lnum(speed)}, bezier = {lstr(curve)}"
    if len(parts) > 4 and parts[4]:
        s += f", style = {lstr(parts[4])}"
    return s + " })"


def convert_bezier(v, ctx):
    parts = [p.strip() for p in v.split(",")]
    if len(parts) != 5:
        raise ConvertError(f"{ctx}: bezier needs NAME, X1, Y1, X2, Y2, got {v!r}")
    name, x1, y1, x2, y2 = parts
    return (f'hl.curve({lstr(name)}, {{ type = "bezier", points = {{ {{ {lnum(x1)}, {lnum(y1)} }}, '
            f'{{ {lnum(x2)}, {lnum(y2)} }} }} }})')


def convert_env(v, ctx):
    name, sep, val = v.partition(",")
    if not sep or not name.strip():
        raise ConvertError(f"{ctx}: env needs NAME,VALUE, got {v!r}")
    return f"hl.env({lstr(name.strip())}, {lstr(val.strip())})"


# ---------------------------------------------------------------- source mapping (whole port only)
OPTIONAL_MODULES = {"monitors", "ffx-windows", "droid-windows", "stockpanel-windows"}


def source_stmt(path, ctx, hypr, known=None):
    p = path.strip().replace("~", HOME, 1)
    if p == os.path.join(hypr, "conf.d/*.conf"):
        return 'HyprPort.load_glob("conf.d/*.lua")'
    if p == os.path.join(HOME, ".local/state/omarchy/toggles/hypr/*.conf"):
        return "HyprPort.load_toggles()"
    if p == os.path.join(HOME, ".config/omarchy/current/theme/gum.env.conf"):
        # Omarchy 4.6.1 writes the theme's gum variables as Lua under ~/.local/state (HyprPort.load_theme_env)
        return "HyprPort.load_theme_env()  -- hyprlang sourced ~/.config/omarchy/current/theme/gum.env.conf (gone since Omarchy 4)"
    if p.startswith(os.path.join(HOME, ".config/omarchy/current/theme/")):
        return None  # handled by caller
    if not p.startswith(hypr + "/") or not p.endswith(".conf"):
        raise ConvertError(f"{ctx}: unhandled source {path}")
    rel = p[len(hypr) + 1:-5]
    if known is not None and rel + ".conf" not in known:
        # the module would be loaded but never generated (HyprPort.load skips it at run time)
        raise ConvertError(f"{ctx}: source {path} is not converted: add \"{rel}.conf\" to port_order() "
                           f"in hypr_lua_convert.py, in the order hyprland.conf sources it")
    if rel in OPTIONAL_MODULES:
        return f"HyprPort.load_optional({lstr(rel)})"
    return f"HyprPort.load({lstr(rel)})"


# ---------------------------------------------------------------- one file
class Conv:
    """Converts the hyprlang text of one file. full=True (the whole port) also handles option blocks
    (needs the 0.57 stubs) and `source`; full=False (the twin writer) refuses both."""

    def __init__(self, rel, text, variables=None, full=False, note=_no_note, hypr=None, known=None):
        self.rel = rel
        self.known = known  # whole port: the .conf files port_order() converts
        self.text = text
        self.vars = {} if variables is None else variables
        self.full = full
        self.note = note
        self.hypr = hypr or os.path.join(HOME, ".config/hypr")
        self.out = []
        self.execs = []  # pending exec-once group

    def ctx(self, n):
        return f"{self.rel}:{n}"

    def subst(self, s):
        for name in sorted(self.vars, key=len, reverse=True):
            s = s.replace("$" + name, self.vars[name])
        return s

    def flush_execs(self):
        if not self.execs:
            return
        self.out.append("HyprPort.exec_once({")
        for c in self.execs:
            self.out.append(f"  {lstr(c)},")
        self.out.append("})")
        self.execs = []

    def emit(self, s):
        self.flush_execs()
        self.out.append(s)

    def run(self):
        stack = []  # list of (name, items, lineno)
        for n, raw in enumerate(self.text.split("\n"), 1):
            line, comment = strip_comment(raw)
            if comment is not None:
                comment = lcomment(comment)
            s = line.strip()
            ctx = self.ctx(n)
            if not stack and not s:
                if comment is not None:
                    self.emit(("-- " + comment).rstrip() if comment else "--")
                else:
                    self.emit("")
                continue
            if s.endswith("{"):
                if not self.full:
                    raise ConvertError(f"{ctx}: option blocks are not handled here")
                stack.append((s[:-1].strip(), [], n))
                if comment:
                    stack[-1][1].append(("c", comment))
                continue
            if s == "}":
                if not self.full or not stack:
                    raise ConvertError(f"{ctx}: unexpected }}")
                name, items, ln = stack.pop()
                if stack:
                    stack[-1][1].append(("b", name, items))
                else:
                    self.close_block(name, items, ln)
                continue
            if stack:
                if not s:
                    stack[-1][1].append(("c", comment) if comment is not None else ("blank",))
                    continue
                k, _, v = s.partition("=")
                stack[-1][1].append(("kv", k.strip(), self.subst(v.strip()), n, comment))
                continue
            self.statement(s, comment, ctx)
        self.flush_execs()
        if stack:
            raise ConvertError(f"{self.rel}: unclosed block")
        return self.out

    def statement(self, s, comment, ctx):
        k, _, v = s.partition("=")
        k, v = k.strip(), v.strip()
        tail = ("  -- " + comment) if comment else ""
        if k.startswith("$"):
            self.vars[k[1:]] = self.subst(v)
            self.emit(f"-- ${lcomment(k[1:])} = {lcomment(self.vars[k[1:]])}  (hyprlang variable, inlined below){tail}")
            return
        v = self.subst(v)
        if k == "source":
            if not self.full:
                raise ConvertError(f"{ctx}: keyword 'source' is not handled here")
            st = source_stmt(v, ctx, self.hypr, self.known)
            if st is None:
                self.emit(f"-- source = {lcomment(v)}: the file does not exist today (hyprlang noerror), so nothing is loaded here{tail}")
            else:
                self.emit(st + tail)
        elif k.startswith("bind"):
            self.emit(convert_bind(k, v, ctx, self.note) + tail)
        elif k == "unbind":
            self.emit(convert_unbind(v, ctx) + tail)
        elif k == "windowrule":
            self.emit(convert_inline_rule("window", v, ctx) + tail)
        elif k == "layerrule":
            self.emit(convert_inline_rule("layer", v, ctx) + tail)
        elif k == "exec-once":
            if comment:
                self.flush_execs()
                self.out.append("-- " + comment)
            self.execs.append(hyprq_cmd(v, ctx, self.note))
        elif k == "env":
            self.emit(convert_env(v, ctx) + tail)
        elif k == "monitor":
            self.emit(convert_monitor(v, ctx) + tail)
        elif k == "workspace":
            self.emit(convert_workspace(v, ctx) + tail)
        elif k == "animation":
            self.emit(convert_animation(v, ctx) + tail)
        elif k == "bezier":
            self.emit(convert_bezier(v, ctx) + tail)
        else:
            raise ConvertError(f"{ctx}: keyword {k!r} is not handled here")

    # -------------------------------------------------- option blocks (whole port only)
    def close_block(self, name, items, ln):
        ctx = self.ctx(ln)
        if name == "device":
            self.emit(self.device(items, ctx))
            return
        if name == "windowrule":
            self.emit(self.named_rule(items, ctx))
            return
        if name == "animations":
            # options go to hl.config, bezier/animation keywords become hl.curve/hl.animation
            opts = [it for it in items if not (it[0] == "kv" and it[1] in ("bezier", "animation"))]
            self.emit(self.config_call(name, opts, ctx))
            for it in items:
                if it[0] == "kv" and it[1] == "bezier":
                    self.emit(convert_bezier(it[2], self.ctx(it[3])))
                elif it[0] == "kv" and it[1] == "animation":
                    self.emit(convert_animation(it[2], self.ctx(it[3])))
            return
        if not any(it[0] in ("kv", "b") for it in items):
            body = [f"-- {it[1]}" for it in items if it[0] == "c"]
            self.emit(f"-- ({lcomment(name)} {{}} has no settings in the hyprlang file)")
            for b in body:
                self.emit(b)
            return
        self.emit(self.config_call(name, items, ctx))

    def config_call(self, name, items, ctx):
        lines = ["hl.config({"]
        lines += self.render_table(name, items, name, 1)
        lines.append("})")
        return "\n".join(lines)

    def render_table(self, name, items, prefix, depth):
        ind = "  " * depth
        out = [f"{ind}{lkey(name)} = {{"]
        # group dotted keys (col.active_border) into nested tables
        nested = {}
        order = []
        for it in items:
            if it[0] == "kv" and it[1] in ("bezier", "animation"):
                continue
            if it[0] == "kv" and "." in it[1]:
                head, rest = it[1].split(".", 1)
                if head not in nested:
                    nested[head] = []
                    order.append(("n", head))
                nested[head].append(("kv", rest, it[2], it[3], it[4]))
            else:
                order.append(("i", it))
        for kind, x in order:
            if kind == "n":
                out += self.render_table(x, nested[x], prefix + "." + x, depth + 1)
                continue
            it = x
            if it[0] == "c":
                out.append(f"{ind}  -- {it[1]}".rstrip())
            elif it[0] == "blank":
                out.append("")
            elif it[0] == "b":
                out += self.render_table(it[1], it[2], prefix + "." + it[1], depth + 1)
            elif it[0] == "kv":
                key = prefix + "." + it[1]
                ctx = self.ctx(it[3])
                okey = OPT_RENAMES.get(key, key)
                if okey != key:
                    self.note(ctx, f"option {key} is named {okey} in 0.57")
                lk = lkey(okey.rsplit(".", 1)[1])
                tail = f"  -- {it[4]}" if it[4] else ""
                val, why = option_value(okey, it[2], ctx, self.note)
                if why:
                    out.append(f"{ind}  {lk} = {val},  -- {why}{(' ' + tail.strip()) if tail else ''}")
                else:
                    out.append(f"{ind}  {lk} = {val},{tail}")
        # trim blank lines at the edges
        while len(out) > 1 and out[1] == "":
            out.pop(1)
        while out and out[-1] == "":
            out.pop()
        out.append(f"{ind}}},")
        return out

    def device(self, items, ctx):
        fields_ = []
        comments = []
        for it in items:
            if it[0] == "c":
                comments.append(f"  -- {it[1]}")
            elif it[0] == "kv":
                k, v = it[1], it[2]
                if k == "name" or k in DEVICE_STR:
                    lv = lstr(v)
                elif k in DEVICE_BOOL:
                    lv = lbool(v, ctx)
                else:
                    lv = lnum(v)
                fields_ += comments
                comments = []
                fields_.append(f"  {lkey(k)} = {lv},")
        return "hl.device({\n" + "\n".join(fields_) + "\n})"

    def named_rule(self, items, ctx):
        name = None
        matches, effects = [], []
        for it in items:
            if it[0] != "kv":
                continue
            k, v = it[1], it[2]
            if k == "name":
                name = v
            elif k.startswith("match:"):
                p = k[6:]
                matches.append((p, match_value(p, v, ctx)))
            else:
                effects.append((k, rule_effect(k, v, "window", ctx)))
        return render_rule("window", name, matches, effects)


def module_text(rel, lines, prologue="", epilogue=""):
    """Collapse runs of blank lines, add the header (and for the entry file the prologue/epilogue)."""
    text = []
    for line in "\n".join(lines).split("\n"):
        if line == "" and text and text[-1] == "":
            continue
        text.append(line)
    while text and text[0] == "":
        text.pop(0)
    header = f"-- Ported from ~/.config/hypr/{lcomment(rel)} (hyprlang) to Hyprland 0.57 Lua.\n"
    return prologue + header + "\n" + "\n".join(text).rstrip() + "\n" + epilogue


def convert_text(text, rel):
    """hyprlang text of one per-machine file (~/.config/hypr/REL) -> Lua module text (the twin writer).
    Option blocks and `source` raise ConvertError."""
    return module_text(rel, Conv(rel, text).run())


# ---------------------------------------------------------------- validation
def find_luac():
    for name in ("luac", "luac5.4", "luac5.3"):
        p = shutil.which(name)
        if p:
            return p
    return None


def lua_sanity(text):
    """Pure-Python check used when no luac is installed: every string, long string and comment ends,
    brackets balance, and nothing but whitespace, names, numbers and Lua punctuation is outside them.
    Returns an error message or None. Not a full parser: luac -p is the real check."""
    i, n = 0, len(text)
    stack = []
    pairs = {")": "(", "}": "{", "]": "["}
    line = 1

    def long_bracket(j):
        m = re.match(r"\[(=*)\[", text[j:])
        return m

    while i < n:
        c = text[i]
        if c == "\n":
            line += 1
            i += 1
            continue
        if text.startswith("--", i):
            m = long_bracket(i + 2)
            if m:
                end = text.find("]" + m.group(1) + "]", i + 2 + len(m.group(0)))
                if end < 0:
                    return f"line {line}: unfinished long comment"
                line += text.count("\n", i, end)
                i = end + len(m.group(1)) + 2
            else:
                j = text.find("\n", i)
                if "\r" in text[i:(j if j >= 0 else n)]:
                    return f"line {line}: carriage return inside a comment"
                i = n if j < 0 else j
            continue
        if c in "\"'":
            j = i + 1
            while j < n and text[j] != c:
                if text[j] in "\n\r":
                    return f"line {line}: unfinished string"
                if text[j] == "\\":
                    j += 1
                j += 1
            if j >= n:
                return f"line {line}: unfinished string"
            i = j + 1
            continue
        if c == "[":
            m = long_bracket(i)
            if m:
                end = text.find("]" + m.group(1) + "]", i + len(m.group(0)))
                if end < 0:
                    return f"line {line}: unfinished long string"
                line += text.count("\n", i, end)
                i = end + len(m.group(1)) + 2
                continue
        if c in "({[":
            stack.append((c, line))
        elif c in ")}]":
            if not stack or stack[-1][0] != pairs[c]:
                return f"line {line}: unbalanced {c!r}"
            stack.pop()
        elif not (c.isspace() or c.isalnum() or c in "_.,;:=+-*/%^#&~|<>"):
            return f"line {line}: unexpected character {c!r}"
        i += 1
    if stack:
        return f"line {stack[-1][1]}: {stack[-1][0]!r} never closed"
    return None


def find_lua():
    for name in ("lua", "lua5.5", "lua5.4", "lua5.3"):
        p = shutil.which(name)
        if p:
            return p
    return None


# Compiles stdin as a text chunk and never runs it (load() only parses).
LUA_PARSE = ('local s = io.read("a") local f, e = load(s, "=module", "t") '
             'if not f then io.stderr:write(e) os.exit(1) end')


def validate_lua(text, name="module"):
    """Raise ConvertError unless text is a Lua chunk that parses. Nothing is executed. Returns how
    it was checked: "luac" (luac -p), "lua" (load() in a standalone interpreter, when there is no
    luac) or "sanity" (lua_sanity, a lexical check that misses grammar errors, when neither is
    installed; hypr_lua_twin.py then refuses to replace an existing twin)."""
    data = text.encode("utf-8", "surrogateescape")
    luac, lua = find_luac(), find_lua()
    if luac or lua:
        how, cmd = ("luac", [luac, "-p", "-"]) if luac else ("lua", [lua, "-E", "-e", LUA_PARSE])
        try:
            r = subprocess.run(cmd, input=data, capture_output=True, timeout=30)
        except (OSError, subprocess.SubprocessError) as e:
            raise ConvertError(f"{name}: {how} could not run: {e}") from None
        if r.returncode != 0:
            msg = r.stderr.decode("utf-8", "replace").strip().replace("\n", " ")
            raise ConvertError(f"{name}: generated Lua does not parse: {msg}")
        return how
    err = lua_sanity(text)
    if err:
        raise ConvertError(f"{name}: generated Lua does not parse: {err}")
    return "sanity"


def read_conf(path):
    with open(path, encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read()


def write_text(path, text):
    with open(path, "w", encoding="utf-8", errors="surrogateescape", newline="") as f:
        f.write(text)


# ---------------------------------------------------------------- the whole port
def port_order(hypr):
    """Files in the order hyprland.conf sources them (variables carry over between files, as in hyprlang)."""
    return [
        "omarchy3-defaults/autostart.conf",
        "omarchy3-defaults/bindings/media.conf",
        "omarchy3-defaults/bindings/clipboard.conf",
        "omarchy3-defaults/bindings/tiling-v2.conf",
        "omarchy3-defaults/bindings/utilities.conf",
        "omarchy3-defaults/envs.conf",
        "omarchy3-defaults/looknfeel.conf",
        "omarchy3-defaults/input.conf",
        "omarchy3-defaults/windows.conf",
        "omarchy3-defaults/apps.conf",
    ] + [f"omarchy3-defaults/apps/{n}.conf" for n in
         "bitwarden browser hyprshot jetbrains localsend pip qemu retroarch steam geforce moonlight system telegram typora terminals walker webcam-overlay".split()] + [
        "omarchy3-defaults/apps/1password.conf",
        "omarchy3-defaults/apps/davinci-resolve.conf",
        "omarchy3-defaults/theme-hyprland.conf",
        "envs.conf", "monitors.conf", "input.conf", "bindings.conf", "looknfeel.conf", "autostart.conf",
    ] + sorted("conf.d/" + f for f in os.listdir(os.path.join(hypr, "conf.d")) if f.endswith(".conf")) + [
        "ffx-windows.conf", "droid-windows.conf", "stockpanel-windows.conf",
        "hyprland.conf",
    ]


ENTRY_PROLOGUE = r'''-- Hyprland 0.57 Lua port of the hyprlang desktop (hyprland.conf and everything it sources).
-- Generated by ~/.config/hypr/scripts/hypr_lua_convert.py; edit the .conf files and regenerate, or
-- edit here and keep the generator in step.
--
-- Install: this file is meant to be loaded as ~/.config/hypr/hyprland.lua (copy or symlink it there);
-- the modules stay in ~/.config/hypr/lua-port/. Nothing below depends on where this file itself lives.
--
-- Environment knobs (all optional):
--   HYPR_PORT_DIR=/path           load the modules from another folder (default: $XDG_CONFIG_HOME/hypr/lua-port)
--   HYPR_PORT_NO_AUTOSTART=1      register no autostart at all (for a test instance)
--   OMARCHY_PATH=/path            where Omarchy's own Lua modules live (default /usr/share/omarchy)
--
-- Module files mirror the hyprlang files one to one: omarchy3-defaults/bindings/media.conf is
-- omarchy3-defaults/bindings/media.lua, conf.d/00-local.conf is conf.d/00-local.lua, and so on.
-- Per-machine modules (monitors, conf.d/*, ffx-windows, droid-windows, stockpanel-windows) are optional:
-- a missing file is skipped without an error. A module that is missing or fails is skipped, the rest
-- still load, and every such failure is reported as one config error at the very end of this file
-- (hyprctl configerrors). Inside Hyprland an error raised while a module runs is reported by Hyprland
-- itself and does not stop the load either.

local function env_or(name, fallback)
  local value = os.getenv(name)
  if value == nil or value == "" then
    return fallback
  end
  return value
end

local home = env_or("HOME", "")
local config_home = env_or("XDG_CONFIG_HOME", home .. "/.config")
local state_home = env_or("XDG_STATE_HOME", home .. "/.local/state")

HyprPort = {
  home = home,
  config_home = config_home,
  state_home = state_home,
  dir = env_or("HYPR_PORT_DIR", config_home .. "/hypr/lua-port"),
  omarchy_path = env_or("OMARCHY_PATH", "/usr/share/omarchy"),
  autostart = os.getenv("HYPR_PORT_NO_AUTOSTART") ~= "1",
  failures = {},
}

local function file_exists(path)
  local f = io.open(path, "r")
  if f then
    f:close()
    return true
  end
  return false
end

local function shell_quote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

-- Base names of the regular *.lua files in dir (no symlinks), sorted. Read-only listing, the same
-- shell loop Omarchy's own require_all uses; no match or no directory gives an empty list.
local function list_lua(dir)
  local names = {}
  local pipe = io.popen("for f in " .. shell_quote(dir) .. "/*.lua; do [ -f \"$f\" ] && [ ! -L \"$f\" ] && printf '%s\\n' \"${f##*/}\"; done 2>/dev/null")
  if pipe then
    for name in pipe:lines() do
      table.insert(names, name)
    end
    pipe:close()
  end
  table.sort(names)
  return names
end

-- Record a module that could not be loaded; HyprPort.finish() reports them all at the end.
function HyprPort.fail(what, err)
  table.insert(HyprPort.failures, what .. ": " .. tostring(err))
end

-- Run fn(...) and record a failure instead of letting it stop the rest of the config.
local function isolated(what, fn, ...)
  local ok, res = pcall(fn, ...)
  if ok then
    return res
  end
  HyprPort.fail(what, res)
end

-- Load PATH (absolute, without ".lua"). Inside Hyprland, require() takes an absolute path, tracks the
-- file for autoreload, and turns an error inside the module into a config error instead of aborting
-- the rest of the config. Plain Lua (omarchy-menu-keybindings dofile()s hyprland.lua with a stub `hl`
-- to list the binds) only knows module names, so there the file is run with dofile instead.
function HyprPort.require(path)
  local ok, res = pcall(require, path)
  if ok then
    return res
  end
  if tostring(res):find("module '" .. path .. "' not found", 1, true) then
    if file_exists(path .. ".lua") then
      return dofile(path .. ".lua")
    end
    error("no such file: " .. path .. ".lua", 0)
  end
  error(res, 0)
end

function HyprPort.load(rel)
  return isolated(rel, HyprPort.require, HyprPort.dir .. "/" .. rel)
end

function HyprPort.load_optional(rel)
  if file_exists(HyprPort.dir .. "/" .. rel .. ".lua") then
    return HyprPort.load(rel)
  end
end

-- Every file matching the pattern, in sorted order (like `source = dir/*.conf`); no match is not an error.
-- Hyprland's require() expands the glob itself (and reports a failing file itself); plain Lua gets the
-- files one by one.
function HyprPort.load_glob(pattern)
  local ok, err = pcall(require, HyprPort.dir .. "/" .. pattern)
  if ok then
    return
  end
  if not tostring(err):find("not found", 1, true) then
    HyprPort.fail(pattern, err)
    return
  end
  local dir = pattern:match("^(.*)/%*%.lua$")
  if not dir then
    return
  end
  for _, name in ipairs(list_lua(HyprPort.dir .. "/" .. dir)) do
    HyprPort.load(dir .. "/" .. name:gsub("%.lua$", ""))
  end
end

-- An absolute *.lua file outside the port, when it exists (Omarchy state files).
function HyprPort.load_file_optional(file)
  if file_exists(file) then
    return isolated(file, HyprPort.require, (file:gsub("%.lua$", "")))
  end
end

-- GUM_* and the generic gum colour variables of the current theme. Omarchy 4.6.1's omarchy-theme-set
-- writes them to ~/.local/state/omarchy/current/theme/gum_env.lua (always under ~/.local/state, whatever
-- XDG_STATE_HOME says) and its stock envs.lua loads that file; the hyprlang config sourced the old
-- ~/.config/omarchy/current/theme/gum.env.conf, which no longer exists.
function HyprPort.load_theme_env()
  HyprPort.load_file_optional(HyprPort.home .. "/.local/state/omarchy/current/theme/gum_env.lua")
end

-- Last line of hyprland.lua: every module that could not be loaded, as one config error. Raised after
-- everything else has registered, so the desktop still gets all the rest.
function HyprPort.finish()
  if #HyprPort.failures > 0 then
    error("lua-port: skipped " .. #HyprPort.failures .. " module(s):\n" .. table.concat(HyprPort.failures, "\n"), 0)
  end
end

-- ------------------------------------------------------------------ Omarchy's `o` table
-- Omarchy 4.6.1 commands call into the running config with `hyprctl eval` / `hyprctl dispatch` and
-- expect the global table `o` that Omarchy's own Lua tree defines, and its toggle files (copied into
-- ~/.local/state/omarchy/toggles/hypr/ by omarchy-hyprland-toggle) call o.window and
-- require("default.hypr.glass").
--
-- Omarchy's own helper modules are used when this machine has them: $OMARCHY_PATH is put on
-- package.path (after everything else, as default.hypr.*), and default.hypr.helpers is loaded. It only
-- defines functions (o.window, o.has_tag, o.bind, ...) and binds or styles nothing, so it brings in no
-- stock binds and no stock looks. Toggle files find default.hypr.glass the same way. Not loaded, on
-- purpose: default.hypr.monitor-workspaces (renumbers workspaces per monitor, which the 40 fixed
-- workspaces here do not want) and default.hypr.workspace-modes (titlebar plugin, shadows, opacity).
-- What the port provides itself, only where stock did not already:
--   o.window, o.has_tag   minimal versions, when Omarchy's helpers are not installed
--   o.workspaces.focus / move_window  global workspace numbers, as `dispatch workspace N` did
--                         (omarchy-hyprland-window-close-all ends with `o.workspaces.focus(1)`)
--   o.workspace_mode      Super+L (omarchy-hyprland-workspace-layout-toggle), the saved layouts in
--                         ~/.local/state/omarchy/workspace-layouts/*.lua and the default layout
--                         (omarchy-hyprland-workspace-layout-default); see below
--   o.bind_expressions    filled for the function binds here, so the keybindings menu can list and replay them
-- Deliberately absent: o.monitor_settings (omarchy-hyprland-monitor-persist checks for it and skips the
-- GDK_SCALE refresh; Super+/ runs ~/.config/hypr/scripts/monitor-scale.sh here).
o = o or {}

package.path = package.path .. ";" .. HyprPort.omarchy_path .. "/?.lua"

-- default.hypr.NAME from $OMARCHY_PATH, or nil when this machine does not have it.
function HyprPort.stock(name)
  local module = "default.hypr." .. name
  if not package.searchpath(module, package.path) then
    return nil
  end
  return isolated("Omarchy module " .. module, require, module)
end

HyprPort.stock("helpers")

o.bind_commands = o.bind_commands or {}
o.bind_expressions = o.bind_expressions or {}
o.floating_apps = o.floating_apps or { class = {}, title = {}, tags = {}, tagged = {} }

if type(o.has_tag) ~= "function" then
  -- Dynamic tags carry their name; rule-applied tags carry a trailing "*".
  function o.has_tag(window, name)
    for _, tag in ipairs(type(window.tags) == "table" and window.tags or {}) do
      if tag == name or tag == name .. "*" then
        return true
      end
    end
    return false
  end
end

if type(o.window) ~= "function" then
  function o.window(match, rules)
    rules.match = rules.match or {}
    if type(match) == "string" then
      rules.match.class = match
    else
      for key, value in pairs(match) do
        rules.match[key] = value
      end
    end
    return hl.window_rule(rules)
  end
end

-- A function bind with the Lua expression that rebuilds it, for the keybindings menu.
local function expression_bind(fn, expression)
  o.bind_expressions[fn] = expression
  return fn
end

o.workspaces = o.workspaces or {}
if type(o.workspaces.focus) ~= "function" then
  function o.workspaces.focus(slot, monitor_name)
    return expression_bind(function()
      if monitor_name then
        hl.dispatch(hl.dsp.focus({ monitor = monitor_name }))
      end
      hl.dispatch(hl.dsp.focus({ workspace = tostring(slot) }))
    end, "o.workspaces.focus(" .. string.format("%q", tostring(slot)) .. (monitor_name and ", " .. string.format("%q", monitor_name) or "") .. ")")
  end
end
if type(o.workspaces.move_window) ~= "function" then
  function o.workspaces.move_window(slot, follow)
    return expression_bind(function()
      hl.dispatch(hl.dsp.window.move({ workspace = tostring(slot), follow = follow ~= false }))
    end, "o.workspaces.move_window(" .. string.format("%q", tostring(slot)) .. (follow == false and ", false" or "") .. ")")
  end
end

-- hyprlang `fullscreenstate I C`: set the window to internal mode I and client mode C, or back to
-- (0, 0) when it is in exactly that state already. hl.dsp.window.fullscreen_state's own toggle
-- differs when only one of the two modes matches (from (2, 2), `0 2` gave (0, 2) on 0.56 and gives
-- (0, 0) with action = "toggle"), so the state is read first.
function HyprPort.fullscreen_state(internal, client)
  return expression_bind(function()
    local window = hl.get_active_window()
    local at = window and window.fullscreen == internal and window.fullscreen_client == client
    hl.dispatch(hl.dsp.window.fullscreen_state({ internal = internal, client = client, action = at and "unset" or "set" }))
  end, "HyprPort.fullscreen_state(" .. internal .. ", " .. client .. ")")
end

-- ------------------------------------------------------------------ workspace modes
-- Same contract as Omarchy 4.6.1's default/hypr/workspace-modes.lua, without its looks: dwindle and
-- scrolling are Hyprland's own tiled layouts (a workspace rule, exactly as stock does it); floating
-- floats the windows there. As in stock:
--   * the windows a floating workspace floats are tagged, and only those tile again when the mode ends
--     (a window floating on its own account, pinned or fullscreen is left alone);
--   * a window opening on a floating workspace floats through a window rule that matches the floating
--     workspaces as id ranges and tags it, and is claimed as it opens, so it tiles again later too;
--     apps with float rules of their own, and modal dialogs, are left out of that rule;
--   * o.workspace_mode({ default = "floating" }) makes every workspace without a mode of its own float;
--   * a window carried to another workspace is floated or tiled for the mode there;
--   * after the saved layouts load (also on every reload), every open window is brought in line.
-- Not done here (stock looks): titlebars, cascading and sizing of floated windows, shadows, opacity.
local FLOATED_TAG = "hyprport-mode-floated"
local OPENED_TAG = "hyprport-mode-opened"
local OPEN_RULE = "hyprport-floating-open-"
local LAST_WORKSPACE = 2147483647
HyprPort.workspace_modes = {}
HyprPort.default_mode = nil
local open_rules = 0
local watching = false
local syncing = false

-- hl.get_windows and friends; an empty list outside the compositor (the keybindings menu's stub).
local function query(fn, ...)
  if type(hl[fn]) ~= "function" then
    return {}
  end
  local ok, res = pcall(hl[fn], ...)
  if ok and type(res) == "table" then
    return res
  end
  return {}
end

local function dispatch(d)
  if type(hl.dispatch) == "function" then
    hl.dispatch(d)
  end
end

local function floating_workspace(id)
  id = tonumber(id)
  if not id or id < 1 then
    return false
  end
  local mode = HyprPort.workspace_modes[tostring(id)]
  if mode then
    return mode == "floating"
  end
  return HyprPort.default_mode == "floating"
end

local function anything_floats()
  if HyprPort.default_mode == "floating" then
    return true
  end
  for _, mode in pairs(HyprPort.workspace_modes) do
    if mode == "floating" then
      return true
    end
  end
  return false
end

local function floating_ranges()
  local ranges = {}
  if HyprPort.default_mode == "floating" then
    local tiled = {}
    for id, mode in pairs(HyprPort.workspace_modes) do
      local n = tonumber(id)
      if n and n >= 1 and mode ~= "floating" then
        table.insert(tiled, n)
      end
    end
    table.sort(tiled)
    local from = 1
    for _, n in ipairs(tiled) do
      if n > from then
        table.insert(ranges, { from, n - 1 })
      end
      from = n + 1
    end
    table.insert(ranges, { from, LAST_WORKSPACE })
  else
    for id, mode in pairs(HyprPort.workspace_modes) do
      local n = tonumber(id)
      if n and n >= 1 and mode == "floating" then
        table.insert(ranges, { n, n })
      end
    end
    table.sort(ranges, function(a, b) return a[1] < b[1] end)
  end
  return ranges
end

-- Every window but those of apps with float rules of their own (directly or through a tag a float
-- rule floats), as stock does it.
local function not_floating_on_their_own(match)
  local floating = o.floating_apps
  local excluded = { class = {}, title = {} }
  local seen = { class = {}, title = {} }
  local function add(key, pattern)
    if not seen[key][pattern] then
      seen[key][pattern] = true
      table.insert(excluded[key], pattern)
    end
  end
  for _, key in ipairs({ "class", "title" }) do
    for _, pattern in ipairs(floating[key] or {}) do
      add(key, pattern)
    end
  end
  for tag in pairs(floating.tags or {}) do
    for _, tagged in ipairs((floating.tagged or {})[tag] or {}) do
      add(tagged.key, tagged.pattern)
    end
  end
  for _, key in ipairs({ "class", "title" }) do
    if #excluded[key] > 0 then
      local alternatives = {}
      for _, pattern in ipairs(excluded[key]) do
        table.insert(alternatives, "(?:" .. pattern .. ")")
      end
      match[key] = "negative:" .. table.concat(alternatives, "|")
    end
  end
  return match
end

local function sync_open_rules()
  if syncing then
    return
  end
  syncing = true
  -- an error must not leave syncing set (that would stop every later sync), so it is
  -- caught, the flag cleared, and the error raised again
  local ok, err = pcall(function()
    local ranges = floating_ranges()
    for i, range in ipairs(ranges) do
      hl.window_rule({
        name = OPEN_RULE .. i,
        enabled = true,
        match = not_floating_on_their_own({ workspace = string.format("r[%d-%d]", range[1], range[2]), modal = false }),
        float = true,
        tag = "+" .. OPENED_TAG,
      })
    end
    for i = #ranges + 1, open_rules do
      hl.window_rule({ name = OPEN_RULE .. i, enabled = false })
    end
    open_rules = math.max(open_rules, #ranges)
  end)
  syncing = false
  if not ok then
    error(err, 0)
  end
end
o.floating_apps_changed = sync_open_rules

-- Record what floats on its own account (class/title patterns of float rules, tags float rules
-- float, and the patterns of rules that add such tags), the way stock's o.window does, for the rules
-- every module here registers with hl.window_rule directly.
local raw_window_rule = hl.window_rule
-- A rule registered again (a runtime update, hyprq, a reload of one module) adds nothing new.
local function add_pattern(list, pattern)
  for _, known in ipairs(list) do
    if known == pattern then
      return false
    end
  end
  table.insert(list, pattern)
  return true
end
local function add_tagged(list, key, pattern)
  for _, known in ipairs(list) do
    if known.key == key and known.pattern == pattern then
      return false
    end
  end
  table.insert(list, { key = key, pattern = pattern })
  return true
end
local function record_floating(rules)
  if type(rules) ~= "table" or type(rules.match) ~= "table" then
    return false
  end
  local match, apps, changed = rules.match, o.floating_apps, false
  if rules.float == true then
    if type(match.tag) == "string" and match.class == nil and match.title == nil and not apps.tags[match.tag] then
      apps.tags[match.tag] = true
      changed = true
    end
    for _, key in ipairs({ "class", "title" }) do
      if type(match[key]) == "string" and add_pattern(apps[key], match[key]) then
        changed = true
      end
    end
  end
  if type(rules.tag) == "string" and rules.tag:sub(1, 1) == "+" then
    local tag = rules.tag:sub(2)
    apps.tagged[tag] = apps.tagged[tag] or {}
    for _, key in ipairs({ "class", "title" }) do
      if type(match[key]) == "string" and add_tagged(apps.tagged[tag], key, match[key]) then
        changed = true
      end
    end
  end
  return changed
end
if type(raw_window_rule) == "function" then
  -- The enable state each named rule was last given, for hyprq: a `keyword windowrule[NAME]:field`
  -- keeps a rule's state, and hyprctl eval runs in this state, so it reads it here.
  HyprPort.rule_enabled = {}
  hl.window_rule = function(rules)
    if not syncing and record_floating(rules) and anything_floats() then
      sync_open_rules()
    end
    local rule = raw_window_rule(rules)
    if type(rules) == "table" and type(rules.name) == "string" and rules.name ~= "" then
      HyprPort.rule_enabled[rules.name] = rules.enabled ~= false -- only a boolean false disables (LuaBindingsConfigRules.cpp)
    end
    return rule
  end
end

local function set_claimed(window, claimed)
  dispatch(hl.dsp.window.tag({ tag = (claimed and "+" or "-") .. FLOATED_TAG, window = window }))
end

local function set_floating(window, floating)
  dispatch(hl.dsp.window.float({ action = floating and "on" or "off", window = window }))
end

local function claimed()
  local addresses = {}
  for _, window in ipairs(query("get_windows", { tag = FLOATED_TAG })) do
    addresses[window.address] = true
  end
  return addresses
end

-- Every tiled window is claimed before any of them is floated (floating one member of a group floats
-- the rest, which a single pass would then leave unclaimed).
local function float_for_mode(windows)
  local claiming = {}
  for _, window in ipairs(windows) do
    if not window.floating and (window.fullscreen or 0) == 0 then
      set_claimed(window, true)
      table.insert(claiming, window)
    end
  end
  for _, window in ipairs(claiming) do
    set_floating(window, true)
  end
end

local function tile_for_mode(window, mine)
  if not mine[window.address] or window.pinned then
    return
  end
  set_claimed(window, false)
  set_floating(window, false)
end

-- The workspace is passed in when a window is still on its way to it.
local function arrange(windows, workspace)
  local floating = {}
  local mine = claimed()
  for _, window in ipairs(windows) do
    local id = tonumber(workspace and workspace.id or (window.workspace and window.workspace.id))
    if id and id >= 1 then
      if floating_workspace(id) then
        table.insert(floating, window)
      else
        tile_for_mode(window, mine)
      end
    end
  end
  float_for_mode(floating)
end

local function watch()
  if watching or type(hl.on) ~= "function" then
    return
  end
  watching = true
  hl.on("window.open", function(window)
    -- a rule's tag leaves with the rule, so the window the open rule floated is claimed for good now
    if o.has_tag(window, OPENED_TAG) then
      set_claimed(window, true)
    end
    arrange({ window })
  end)
  -- a move is still being committed when this fires; let it land first
  hl.on("window.move_to_workspace", function(window, workspace)
    if type(hl.timer) == "function" then
      hl.timer(function()
        arrange({ window }, workspace)
      end, { type = "oneshot", timeout = 1 })
    else
      arrange({ window }, workspace)
    end
  end)
end

function o.workspace_mode(spec)
  watch()
  if spec.default then
    HyprPort.default_mode = spec.default
    if spec.default ~= "floating" then
      hl.config({ general = { layout = spec.default } })
    end
    sync_open_rules()
    return
  end
  local workspace = tostring(spec.workspace)
  -- floating keeps whatever tiled layout the workspace had
  if spec.mode ~= "floating" then
    hl.workspace_rule({ workspace = workspace, layout = spec.mode })
  end
  HyprPort.workspace_modes[workspace] = spec.mode
  if not HyprPort.loading_layouts then
    arrange(query("get_workspace_windows", workspace))
  end
  sync_open_rules()
end

-- After the saved modes have loaded (config load and every reload): bring the open windows in line,
-- including ones a mode floated before the reload whose workspace no longer floats.
function HyprPort.apply_workspace_modes()
  if anything_floats() or #query("get_windows", { tag = FLOATED_TAG }) > 0 then
    watch()
  end
  if watching then
    arrange(query("get_windows"))
  end
end

-- ~/.local/state/omarchy/toggles/hypr/*.lua: Omarchy 4 toggle flags (omarchy-hyprland-toggle writes
-- them). The hyprlang config sourced the *.conf of the same folder. Like Omarchy's own loader this skips
-- symlinks and the two legacy device files that must never run as code. Then, as in Omarchy's
-- toggles.lua, the workspace layouts saved by omarchy-hyprland-workspace-layout-toggle.
function HyprPort.load_toggles()
  local dir = HyprPort.state_home .. "/omarchy/toggles/hypr"
  local skip = { ["touchpad-disabled.lua"] = true, ["touchscreen-disabled.lua"] = true }
  for _, name in ipairs(list_lua(dir)) do
    if not skip[name] then
      isolated("toggle " .. name, HyprPort.require, dir .. "/" .. name:gsub("%.lua$", ""))
    end
  end
  -- A touchpad or touchscreen switched off with omarchy-device-touchpad/-touchscreen stays off across a
  -- restart: Omarchy's toggles.lua re-applies the device name stored (as data) in
  -- toggles/hypr/KIND-disabled-name through default/hypr/disabled-input-device.lua. Same here; a machine
  -- without such a file (or without the stock module) is unaffected.
  local disabled_input_device = HyprPort.stock("disabled-input-device")
  if type(disabled_input_device) == "function" then
    isolated("touchpad disabled state", disabled_input_device, "touchpad")
    isolated("touchscreen disabled state", disabled_input_device, "touchscreen")
  end
  HyprPort.load_workspace_layouts()
end

function HyprPort.load_workspace_layouts()
  local dir = HyprPort.state_home .. "/omarchy/workspace-layouts"
  HyprPort.loading_layouts = true
  for _, name in ipairs(list_lua(dir)) do
    -- one bad saved file must not stop the others
    isolated("workspace layout " .. name, HyprPort.require, dir .. "/" .. name:gsub("%.lua$", ""))
  end
  HyprPort.loading_layouts = false
  isolated("workspace modes", HyprPort.apply_workspace_modes)
end

-- exec-once: run when the compositor has started, never at config parse (so --verify-config and
-- reloads spawn nothing). Each call is one hyprlang exec-once group, run in order.
function HyprPort.exec_once(commands)
  if not HyprPort.autostart then
    return
  end
  hl.on("hyprland.start", function()
    for _, command in ipairs(commands) do
      hl.exec_cmd(command)
    end
  end)
end
'''

ENTRY_EPILOGUE = '''
-- Report every module that could not be loaded (must stay the last line).
HyprPort.finish()
'''


GENERATED_HEADS = ("-- Ported from ~/.config/hypr/", ENTRY_PROLOGUE.split("\n", 1)[0])


def is_generated(path):
    """True for a module this converter wrote (any run): it starts with the module header or the
    entry prologue."""
    try:
        with open(path, "rb") as f:
            head = f.read(200).decode("utf-8", "replace")
    except OSError:
        return False
    return head.startswith(GENERATED_HEADS)


def exchange(a, b):
    """Swap two paths in one step (Linux renameat2 RENAME_EXCHANGE). False when the system or the
    filesystem cannot; other errors raise."""
    try:
        fn = ctypes.CDLL(None, use_errno=True).renameat2
    except (OSError, AttributeError):
        return False
    fn.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    fn.restype = ctypes.c_int
    at_fdcwd, rename_exchange = -100, 2
    if fn(at_fdcwd, os.fsencode(a), at_fdcwd, os.fsencode(b), rename_exchange) == 0:
        return True
    err = ctypes.get_errno()
    if err in (errno.ENOSYS, errno.EINVAL, errno.EOPNOTSUPP):
        return False
    raise OSError(err, os.strerror(err), b)


def install_port(out_dir, modules):
    """Write modules [(rel, text)] into a fresh folder beside out_dir and swap it in. Returns the
    files carried over from the old folder because the converter did not generate them."""
    out = os.path.realpath(out_dir)
    parent, base = os.path.split(out)
    os.makedirs(parent, exist_ok=True)
    if os.path.lexists(out) and not os.path.isdir(out):
        raise ConvertError(f"{out_dir} exists and is not a folder")
    for left in glob.glob(os.path.join(glob.escape(parent), f".{glob.escape(base)}.new-*")):
        shutil.rmtree(left, ignore_errors=True)  # from a run that crashed before its swap
    new = tempfile.mkdtemp(prefix=f".{base}.new-", dir=parent)
    kept, swapped = [], False
    try:
        for out_rel, content in modules:
            dst = os.path.join(new, out_rel)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            write_text(dst, content)
        if not os.path.isdir(out):
            umask = os.umask(0)
            os.umask(umask)
            os.chmod(new, 0o777 & ~umask)
            os.rename(new, out)
            return kept
        os.chmod(new, stat.S_IMODE(os.stat(out).st_mode))
        written = {rel for rel, _ in modules}
        for root, dirs, files in os.walk(out):
            files += [d for d in dirs if os.path.islink(os.path.join(root, d))]  # walk does not enter these
            for name in sorted(files):
                src = os.path.join(root, name)
                rel = os.path.relpath(src, out)
                if rel in written or is_generated(src):
                    continue
                dst = os.path.join(new, rel)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copy2(src, dst, follow_symlinks=False)
                kept.append(rel)
        if exchange(new, out):
            swapped = True  # `new` now holds the old port
        else:
            # no atomic exchange on this filesystem: two renames; a crash between them leaves the old
            # port complete in .NAME.old-*
            old = os.path.join(parent, f".{base}.old-" + os.path.basename(new).rsplit("-", 1)[-1])
            os.rename(out, old)
            try:
                os.rename(new, out)
            except OSError:
                os.rename(old, out)
                raise
            new, swapped = old, True
        shutil.rmtree(new, ignore_errors=True)
        return kept
    except BaseException:
        if not swapped:
            shutil.rmtree(new, ignore_errors=True)
        raise


def convert_port(out_dir, hypr=None, notes_file=None, kept=None):
    """Regenerate the whole port into out_dir. Every module is converted and validated first; nothing
    is written when any of them fails. out_dir is then replaced as a whole (install_port); files in it
    that the converter did not generate are carried over and appended to `kept` when given."""
    hypr = hypr or os.path.join(HOME, ".config/hypr")
    notes = []

    def note(ctx, msg):
        notes.append((ctx, msg))

    variables = {}
    modules = []
    order = port_order(hypr)
    known = set(order)
    for rel in order:
        lines = Conv(rel, read_conf(os.path.join(hypr, rel)), variables, full=True, note=note, hypr=hypr,
                     known=known).run()
        if rel == "hyprland.conf":
            out_rel, content = "hyprland.lua", module_text(rel, lines, ENTRY_PROLOGUE, ENTRY_EPILOGUE)
        else:
            out_rel, content = rel[:-5] + ".lua", module_text(rel, lines)
        validate_lua(content, out_rel)
        modules.append((out_rel, content))
    carried = install_port(out_dir, modules)
    if kept is not None:
        kept.extend(carried)
    if notes_file:
        with open(notes_file, "w") as f:
            for ctx, msg in notes:
                f.write(f"{ctx}: {msg}\n")
    return len(modules), len(notes)


def main(argv):
    hypr, notes_file, out = None, None, None
    it = iter(argv)
    for a in it:
        if a == "--stubs":
            set_stubs(next(it, None))
        elif a == "--src":
            hypr = os.path.abspath(next(it, ""))
        elif a == "--notes":
            notes_file = next(it, None)
        elif a in ("-h", "--help"):
            print(__doc__)
            return 0
        elif out is None:
            out = a
        else:
            out = None
            break
    if not out:
        print("usage: hypr_lua_convert.py [--stubs FILE] [--src DIR] [--notes FILE] OUT_DIR", file=sys.stderr)
        return 2
    kept = []
    try:
        n, k = convert_port(out, hypr, notes_file, kept)
    except (ConvertError, OSError) as e:
        print(f"hypr_lua_convert: {e} (nothing written)", file=sys.stderr)
        return 1
    for rel in kept:
        print(f"hypr_lua_convert: kept {rel} (not written by the converter)", file=sys.stderr)
    print(f"wrote {n} modules to {out}; {k} notes")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
