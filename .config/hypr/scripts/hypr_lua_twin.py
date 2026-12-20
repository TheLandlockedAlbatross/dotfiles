#!/usr/bin/env python3
"""Write the Lua twin of a per-machine hyprlang file for the Hyprland 0.57 Lua port.

Hyprland 0.57 reads only hyprland.lua; the port in ~/.config/hypr/lua-port/ mirrors every
hyprlang file one to one (conf.d/00-local.conf -> lua-port/conf.d/00-local.lua, monitors.conf ->
lua-port/monitors.lua). Scripts that persist a setting by rewriting a .conf call this afterwards,
so the next Lua start (or reload) sees the same setting. On a hyprlang session the twin is just a
file nobody reads yet.

  hypr_lua_twin.py CONF...           write the twin of each CONF (atomic); prints nothing
  hypr_lua_twin.py --stdout CONF     print the Lua instead of writing it
  hypr_lua_twin.py --out FILE CONF   write to FILE instead of the port path

Paths: CONF must lie under $HYPR_CONF_DIR (default ${XDG_CONFIG_HOME:-~/.config}/hypr); the twin
goes to the same relative path under $HYPR_PORT_DIR (default $HYPR_CONF_DIR/lua-port) with .lua for
.conf. A CONF outside HYPR_CONF_DIR, or a missing port directory, is skipped (exit 0): a machine
without the port gets no stray files. HYPR_LUA_TWIN=0 turns the whole thing off.

The conversion is hypr_lua_convert.convert_text(), the code that generated the port, so a twin is
byte-identical to what regenerating the whole port writes for the same file. It handles what these
files hold: comments, blank lines, $variables (of the same file), env, monitor, workspace,
windowrule, layerrule, bind*/unbind, animation, bezier, exec-once. Anything else (option blocks,
`section:key = value`, source) is refused.

Safety: the new Lua is checked before it replaces anything (luac -p when installed, otherwise a
pure-Python sanity check of strings, comments and brackets). On any failure (a construct not handled,
a value that does not convert, Lua that would not parse, an unexpected error) nothing is written,
the old twin stays as it was, the reason goes to stderr AND is appended to the log file
${XDG_STATE_HOME:-~/.local/state}/hypr-lua-twin.log (override: HYPR_LUA_TWIN_LOG; "" or /dev/null
turns logging off). Callers (monitor-scale.sh, monitor-toggle.sh, workspace-map.sh, monitor-picker.py,
vpn-reconfigure, ...) run this from binds with stderr going nowhere, so the log is where a failed twin
shows up: check it after the upgrade (and `hyprctl configerrors`).

Exit: 0 written or skipped; 1 conversion or validation error (nothing written); 2 usage.
"""
import os
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import hypr_lua_convert as hlc  # noqa: E402

ConvertError = hlc.ConvertError
convert_text = hlc.convert_text
HOME = os.path.expanduser("~")
LOG_MAX = 64 * 1024


def conf_dir():
    d = os.environ.get("HYPR_CONF_DIR")
    if d:
        return os.path.abspath(d)
    return os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config"), "hypr")


def port_dir():
    return os.path.abspath(os.environ.get("HYPR_PORT_DIR") or os.path.join(conf_dir(), "lua-port"))


def log_path():
    p = os.environ.get("HYPR_LUA_TWIN_LOG")
    if p is not None:
        return p or None
    return os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.join(HOME, ".local/state"), "hypr-lua-twin.log")


def log_failure(conf, msg):
    """Append one line to the log (kept under LOG_MAX by dropping its older half). Never raises."""
    path = log_path()
    if not path or path == os.devnull:
        return
    try:
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        if os.path.exists(path) and os.path.getsize(path) > LOG_MAX:
            with open(path, "rb") as f:
                data = f.read()
            with open(path, "wb") as f:
                f.write(data[len(data) // 2:].split(b"\n", 1)[-1])
        line = f"{time.strftime('%Y-%m-%d %H:%M:%S')} {conf}: {msg} (Lua twin not written)\n"
        with open(path, "a", encoding="utf-8", errors="replace") as f:
            f.write(line.replace("\r", "\\r"))
    except OSError:
        pass


def twin_path(conf):
    """Port path for CONF, or None when CONF is not under the hypr config dir."""
    conf = os.path.abspath(conf)
    base = conf_dir()
    if not conf.startswith(base + os.sep) or not conf.endswith(".conf"):
        return None
    rel = os.path.relpath(conf, base)
    return os.path.join(port_dir(), rel[:-5] + ".lua")


def write_atomic(path, content):
    d = os.path.dirname(path)
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix="." + os.path.basename(path) + ".", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape", newline="") as f:
            f.write(content)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def lua_for(conf, rel, checked=None):
    """Convert and validate; raises ConvertError (or OSError) on any problem. CHECKED, a list,
    gets how the result was checked (see hlc.validate_lua)."""
    lua = convert_text(hlc.read_conf(conf), rel)
    how = hlc.validate_lua(lua, rel[:-5] + ".lua" if rel.endswith(".conf") else rel)
    if checked is not None:
        checked.append(how)
    return lua


def unchanged(path, content):
    try:
        with open(path, encoding="utf-8", errors="surrogateescape", newline="") as f:
            return f.read() == content
    except OSError:
        return False


def write_twin(conf, out=None):
    """Convert CONF and write its twin. Returns the path written, or None when skipped.
    Raises ConvertError (nothing written) when CONF holds something not handled here or the
    result would not parse."""
    if os.environ.get("HYPR_LUA_TWIN") == "0":
        return None
    if out is None:
        out = twin_path(conf)
        if out is None or not os.path.isdir(port_dir()):
            return None
        rel = os.path.relpath(os.path.abspath(conf), conf_dir())
    else:
        rel = os.path.basename(conf)
    try:
        checked = []
        lua = lua_for(conf, rel, checked)
        if checked == ["sanity"] and os.path.lexists(out) and not unchanged(out, lua):
            # without luac or lua only a lexical check ran, which lets grammar errors through:
            # a twin that already exists (and parsed when it was written) is not replaced
            raise ConvertError(f"{rel}: neither luac nor lua is installed to check the new Lua, "
                               "so the existing twin is kept")
        if not unchanged(out, lua):
            write_atomic(out, lua)
    except Exception as e:  # logged here so callers that import this module are covered too
        log_failure(conf, describe(e))
        raise
    return out


def describe(e):
    return str(e) if isinstance(e, (ConvertError, OSError)) else f"internal error {type(e).__name__}: {e}"


def main(argv):
    to_stdout, out, confs = False, None, []
    it = iter(argv)
    for a in it:
        if a == "--stdout":
            to_stdout = True
        elif a == "--out":
            out = next(it, None)
        elif a in ("-h", "--help"):
            print(__doc__)
            return 0
        else:
            confs.append(a)
    if not confs or (out and len(confs) != 1) or (to_stdout and out):
        print("usage: hypr_lua_twin.py [--stdout | --out FILE] CONF...", file=sys.stderr)
        return 2
    rc = 0
    for conf in confs:
        try:
            if to_stdout:
                rel = os.path.relpath(os.path.abspath(conf), conf_dir())
                if rel.startswith(".."):
                    rel = os.path.basename(conf)
                sys.stdout.write(lua_for(conf, rel))
            else:
                write_twin(conf, out)
        except Exception as e:  # any failure keeps the old twin (write_twin has logged it)
            where = "" if to_stdout else f"; logged to {log_path()}"
            print(f"hypr_lua_twin: {conf}: {describe(e)} (Lua twin not written{where})", file=sys.stderr)
            rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
