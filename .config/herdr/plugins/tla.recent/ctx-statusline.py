#!/usr/bin/env python3
"""Claude Code statusLine command that feeds context usage to Herdr.

Claude Code pipes a JSON status snapshot on stdin whenever something changes.
This prints a one-line status for Claude's own footer and, when running inside
a Herdr pane, reports two metadata tokens on that pane:

  ctx       display value, e.g. "42%"   (rows: "$ctx")
  ctx_sort  zero-padded context tokens  (views: {"token": "ctx_sort"})

When tla.recent is in context mode, a changed value also re-sorts the tab row.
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
