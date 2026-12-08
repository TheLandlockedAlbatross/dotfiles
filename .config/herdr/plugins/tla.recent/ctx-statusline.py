#!/usr/bin/env python3
"""Claude Code statusLine command that feeds context usage to Herdr.

Claude Code pipes a JSON status snapshot on stdin whenever something changes.
This prints a one-line status for Claude's own footer and, when running inside
a Herdr pane, reports two metadata tokens on that pane:

  ctx       display value, e.g. "42%"   (rows: "$ctx")
  ctx_sort  zero-padded context tokens  (views: {"token": "ctx_sort"})

When tla.recent is in context mode, a changed value also re-sorts the tab row.
A pilot chat (one with a fleet on record) gets its fleet under the footer line
as a vertical stack: one row per chat with its state and what it is doing now
(from ~/.local/bin/fleet-headlines), plus any fleet it follows on another machine.
Registered in ~/.claude/settings.json under "statusLine".
"""
import json
import os
import socket
import subprocess
import sys
import time
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
SOURCE = "tla.recent:ctx"


def report(pane_id, sock_path, tokens):
    req = {"id": "tla.recent.ctx", "method": "pane.report_metadata",
           "params": {"pane_id": pane_id, "source": SOURCE, "seq": time.time_ns(), "tokens": tokens}}
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(0.5)
    s.connect(sock_path)
    s.sendall((json.dumps(req) + "\n").encode())
    try:
        s.recv(4096)
    except OSError:
        pass
    s.close()


GLYPH = {"working": "●", "done": "✓", "idle": "○", "blocked": "!"}


HEADLINES = os.path.expanduser("~/.local/bin/fleet-headlines")


DIM, BOLD, OFF = "\033[2m", "\033[1m", "\033[0m"
COLOR = {"working": "\033[36m", "done": "\033[32m", "blocked": "\033[31m"}


def span(seconds):
    if seconds is None:
        return ""
    m, sec = divmod(int(seconds), 60)
    h, m = divmod(m, 60)
    return f"{h}h {m:02d}m" if h else f"{m}m {sec:02d}s"


def chats_block(label, chats, note=""):
    """A fleet in the manner of Claude Code's own agent list: a heading with counts, then one
    row per chat (state mark, name with the fleet's name dropped from its front, what it is on
    now, how long, context used) and under each the subagents it is running."""
    if not chats:
        return ""
    prefix = label.split("@")[0].lower() + "-"
    names = []
    for c in chats:
        name = c.get("name", "")
        names.append(name[len(prefix):] if name.lower().startswith(prefix) else name)
    width = max(len(n) for n in names)
    busy = sum(1 for c in chats if c.get("status") == "working")
    count = f"{len(chats)} agent{"" if len(chats) == 1 else "s"}, {busy} working" + (f", {note}" if note else "")
    rows = [f"{BOLD}{label}{OFF} {DIM}· {count}{OFF}"]
    for name, c in zip(names, chats):
        st = c.get("status")
        mark = f"{COLOR.get(st, DIM)}{GLYPH.get(st, st or '?')}{OFF}"
        sp = c.get("spinner") or {}
        verb = ""
        if st == "working":
            took = sp.get("time") or span(c.get("elapsed"))
            meta = [took, f"↓ {sp['tokens']} tokens" if sp.get("tokens") else ""]
            if sp.get("verb") and not sp.get("finished"):
                # Claude Code's own colour for the verb; yellow while it is thinking.
                r, g, b = (215, 175, 0) if sp.get("thinking") else (sp.get("rgb") or (215, 119, 87))
                verb = f"\033[38;2;{r};{g};{b}m{sp['verb']}…{OFF} "
        else:
            ago = f"{st} {span(c.get('since'))} ago" if c.get("since") is not None else (st or "")
            meta = [ago, f"{sp['verb'].lower()} {sp['time']}" if sp.get("finished") else ""]
        if c.get("ctx"):
            meta.append(f"ctx {c['ctx']}")
        tail = f"  {DIM}{' · '.join(x for x in meta if x)}{OFF}" if any(meta) else ""
        head = c.get("headline") or ""
        rows.append(f"{mark} {BOLD if st == 'working' else ''}{name.ljust(width)}{OFF}  {verb}{head if st == 'working' else DIM + head + OFF}{tail}")
        for w in c.get("workers") or []:
            act = w.get("activity") or ""
            act = "" if act.startswith("Bash ") or act == w.get("description") else act
            text = w.get("description", "") + (f": {act}" if act else "")
            took = span(w.get("elapsed"))
            rows.append(f"{' ' * (width + 2)}{DIM}└ {text}{'  ' + took if took else ''}{OFF}")
    return "\n".join(rows)


def remote_block(session_id, state):
    """A pilot that also follows a fleet on another machine: rows 'session-id<TAB>host<TAB>fleet'
    in fleet/remote.tsv. The other machine is asked over ssh in the background, at most every
    10 s, and the footer shows the last answer (with its age once it is over a minute old)."""
    rows = []
    try:
        with open(os.path.join(state, "fleet", "remote.tsv")) as f:
            for row in f:
                cols = row.rstrip("\n").split("\t")
                if len(cols) >= 3 and cols[0] == session_id:
                    rows.append((cols[1], cols[2]))
    except OSError:
        return ""
    out = []
    run = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
    ok = lambda t: bool(t) and all(ch.isalnum() or ch in "-._" for ch in t)
    for host, fleet in rows:
        if not ok(host) or not ok(fleet):
            continue
        cache = os.path.join(run, f"fleet-remote-{host}-{fleet}.json")
        age = None
        try:
            age = time.time() - os.stat(cache).st_mtime
        except OSError:
            pass
        lock = cache + ".lock"
        try:
            busy = time.time() - os.stat(lock).st_mtime < 20
        except OSError:
            busy = False
        if (age is None or age > 10) and not busy:
            open(lock, "w").close()
            cmd = (f"ssh -o BatchMode=yes -o ConnectTimeout=5 {host} .local/bin/fleet-headlines {fleet} --with-pilot > {cache}.tmp 2>/dev/null"
                   f" && [ -s {cache}.tmp ] && mv {cache}.tmp {cache}; rm -f {lock}")
            subprocess.Popen(["sh", "-c", cmd], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                             stderr=subprocess.DEVNULL, start_new_session=True)
        if age is None:
            continue
        try:
            with open(cache) as f:
                got = json.load(f)
        except (OSError, ValueError):
            continue
        chats = got.get("chats", []) if isinstance(got, dict) else got
        pilot = got.get("pilot") if isinstance(got, dict) else None
        block = chats_block(f"{fleet}@{host}", chats, f"{int(age // 60)} min old" if age > 60 else "")
        # The pilot on the other machine gets a row of its own, marked as reached over ssh.
        # Red while that pilot is working, orange while it is not.
        active = bool(pilot) and pilot.get("status") == "working"
        tag = f"{COLOR['blocked'] if active else chr(27) + '[38;2;215;119;87m'}(ssh){OFF}"
        prow = chats_block("x", [dict(pilot, workers=[])]).split("\n")[1:] if pilot else []
        # One heading for the other machine: the pilot's row replaces the fleet's own heading
        # and takes over its counts.
        body = block.split("\n") if block else []
        counts = body[0].split(" ", 1)[1] if body and " " in body[0] else ""
        if prow:
            name = pilot.get("name", "")
            first = prow[0].replace(name, f"{name}{OFF} {counts}", 1) if counts and name in prow[0] else prow[0]
            lines = [f"{tag} {first}"] + body[1:]
        else:
            lines = [f"{tag} {body[0]}"] + body[1:] if body else [f"{tag} {BOLD}{host}{OFF}"]
        out.append("\n".join(lines))
    return "\n".join(out)


def fleet_line(session_id):
    """For a pilot chat: its fleet as a vertical stack under the footer line, one row per chat
    with what it is doing now, plus any fleet it follows on another machine. Else ''.

    Reads the pilot registry kept by ~/.local/bin/fleet; cached for 3 s because the
    statusline can fire every 300 ms.
    """
    if not session_id:
        return ""
    state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    fleet = ""
    try:
        with open(os.path.join(state, "fleet", "pilots.tsv")) as f:
            for row in f:
                cols = row.rstrip("\n").split("\t")
                if len(cols) >= 2 and cols[0] == session_id:
                    fleet = cols[1]
    except OSError:
        pass
    cache = os.path.join(os.environ.get("XDG_RUNTIME_DIR") or "/tmp", f"fleet-statusline-{session_id[:8]}.txt")
    try:
        if time.time() - os.stat(cache).st_mtime < 3:
            with open(cache) as f:
                return f.read()
    except OSError:
        pass
    local = ""
    if fleet:
        try:
            out = subprocess.run([HEADLINES, fleet], capture_output=True, text=True, timeout=3).stdout
            local = chats_block(fleet, json.loads(out))
        except (OSError, ValueError, subprocess.TimeoutExpired):
            local = ""
    line = "\n".join(x for x in (local, remote_block(session_id, state)) if x)
    try:
        with open(cache, "w") as f:
            f.write(line)
    except OSError:
        pass
    return line


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        data = {}
    cw = data.get("context_window") or {}
    used = cw.get("total_input_tokens")
    pct = cw.get("used_percentage")
    size = cw.get("context_window_size")
    model = (data.get("model") or {}).get("display_name") or ""

    parts = [model] if model else []
    if pct is not None:
        parts.append(f"ctx {int(round(pct))}%")
    if used is not None and size:
        parts.append(f"{used // 1000}k/{size // 1000}k")
    print(" · ".join(parts))
    try:
        line = fleet_line(data.get("session_id"))
    except Exception:
        line = ""
    if line:
        print(line)

    pane_id = os.environ.get("HERDR_PANE_ID")
    sock_path = os.environ.get("HERDR_SOCKET_PATH")
    if not pane_id or not sock_path or used is None:
        return
    if used:
        tokens = {"ctx_sort": f"{int(used):08d}", "ctx": f"{int(round(pct))}%" if pct is not None else f"{used // 1000}k"}
    else:
        # No API call yet in this session (fresh or resumed): clear rather than show 0%.
        tokens = {"ctx_sort": None, "ctx": None}

    # Only touch Herdr when the value moved; the statusline can fire every 300 ms.
    state_dir = os.environ.get("HERDR_PLUGIN_STATE_DIR") or os.path.expanduser("~/.local/state/herdr/plugins/tla.recent")
    cache_dir = os.path.join(state_dir, "ctx")
    # Pane ids repeat across herdr sessions, so the socket is part of the key.
    cache = os.path.join(cache_dir, f"{pane_id.replace(':', '_')}_{zlib.crc32(sock_path.encode()):08x}.txt")
    try:
        with open(cache) as f:
            if f.read() == (tokens["ctx_sort"] or ""):
                return
    except OSError:
        pass
    try:
        report(pane_id, sock_path, tokens)
    except OSError:
        return
    os.makedirs(cache_dir, exist_ok=True)
    with open(cache, "w") as f:
        f.write(tokens["ctx_sort"] or "")
    # Keep the tab row in step when context mode is the active sort.
    subprocess.Popen([sys.executable, os.path.join(HERE, "recent.py"), "ctx-changed"],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     env={**os.environ, "HERDR_SOCKET_PATH": sock_path})


if __name__ == "__main__":
    main()
