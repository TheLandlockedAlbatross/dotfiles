#!/usr/bin/env python3
"""tla.recent: tabs and the Agents panel share one order.

Two sorts, one active at a time:
  recent   blocked/done, then working, then idle, most recent state change
           first inside each group (prefix+m)
  ctx      biggest context window first, from the ctx_sort pane token that
           ctx-statusline.py reports from Claude Code (prefix+shift+m)
The tab row is re-sorted to match whenever an agent changes state (or, in ctx
mode, its context size); tabs without an agent keep their relative order at
the end. Pressing the active mode's key turns the mode off.

Run by Herdr as a plugin (startup hook, toggle actions, event hooks) or by hand
with HERDR_SOCKET_PATH pointed at any session's socket.

Pilots view (default session only): the Agents panel lists only pilot chats.
The heading itself reads "pilots" when the session is opened with herdr-pilots. A pilot is a chat on record in the fleet tool's pilots.tsv
(written by `fleet spawn` / `fleet name` from that chat) or one whose title
starts with "pilot". The fleet session, which holds the chats the pilots run,
is never filtered. The `pilots` action shows every chat again, and back.

State lives in HERDR_PLUGIN_STATE_DIR/state.json:
  pilots       bool, default on in the default session; pilot_panes is the last filter sent
  enabled      bool
  mode         "recent" | "ctx"
  saved_order  {workspace_id: [tab_id, ...]} captured when the mode was turned on
"""
import json
import os
import re
import socket
import sys

SOCKET = os.environ.get("HERDR_SOCKET_PATH") or os.path.expanduser("~/.config/herdr/herdr.sock")
STATE_DIR = os.environ.get("HERDR_PLUGIN_STATE_DIR") or os.path.expanduser("~/.local/state/herdr/plugins/tla.recent")
# Plugin state is global across Herdr sessions, but the mode is per session:
# key the file by the session directory so a sandbox session never flips the default one.
SESSION_KEY = os.path.basename(os.path.dirname(os.path.abspath(SOCKET))) or "default"
STATE_FILE = os.path.join(STATE_DIR, f"state-{SESSION_KEY}.json")
PLUGIN_ID = os.environ.get("HERDR_PLUGIN_ID")
# Herdr only accepts plugin: sources from a live plugin; manual runs use their own tag.
SOURCE = f"plugin:{PLUGIN_ID}" if PLUGIN_ID else "tla.recent:manual"
CTX_TOKEN = "ctx_sort"
RECENT_SORT = [
    {"field": "attention", "order": "desc"},        # blocked/done first
    {"field": "status", "order": "desc"},           # then working, unknown, idle (alphabetical desc)
    {"field": "state_change_seq", "order": "desc"},  # most recent change first within a group
]
# Token values are zero-padded strings, so a string sort is a numeric sort.
# Agents without a reported context fall after the rest (missing stays last).
CTX_SORT = [{"field": {"token": CTX_TOKEN}, "order": "desc"}] + RECENT_SORT
MODES = {"recent": ("recent", RECENT_SORT), "ctx": ("context", CTX_SORT)}
# The session you look at keeps its socket straight in ~/.config/herdr; named sessions sit under sessions/<name>.
DEFAULT_SESSION = os.path.basename(os.path.dirname(os.path.dirname(os.path.abspath(SOCKET)))) != "sessions"
PILOTS_FILE = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "fleet", "pilots.tsv")
PILOT_TITLE = re.compile(r"^pilot\b", re.I)


def call(method, params=None):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(5)
    s.connect(SOCKET)
    s.sendall((json.dumps({"id": "tla.recent", "method": method, "params": params or {}}) + "\n").encode())
    buf = b""
    while not buf.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk:
            break
        buf += chunk
    s.close()
    resp = json.loads(buf)
    if "error" in resp:
        raise RuntimeError(f"{method}: {resp['error']}")
    return resp["result"]


def load_state():
    try:
        with open(STATE_FILE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {"enabled": False, "saved_order": {}}


def save_state(state):
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f)
    os.replace(tmp, STATE_FILE)


def notify(title, body=None):
    try:
        call("notification.show", {"title": title, "body": body, "sound": "none"})
    except Exception:
        pass


def tabs_by_workspace():
    order = {}
    for ws in call("workspace.list")["workspaces"]:
        wid = ws["workspace_id"]
        order[wid] = [t["tab_id"] for t in call("tab.list", {"workspace_id": wid})["tabs"]]
    return order


def pilots_on(state):
    return DEFAULT_SESSION and state.get("pilots", True)


def pilot_panes(agents=None):
    """Pane ids of the pilot chats: on record with the fleet tool, or titled "pilot ..."."""
    try:
        with open(PILOTS_FILE) as f:
            recorded = {line.split("\t", 1)[0] for line in f if line.strip()}
    except OSError:
        recorded = set()
    if agents is None:
        agents = call("agent.list")["agents"]
    return sorted(a["pane_id"] for a in agents
                  if (a.get("agent_session") or {}).get("value") in recorded
                  or PILOT_TITLE.match(a.get("terminal_title_stripped") or a.get("name") or ""))


def apply_view(state, agents=None):
    """Send the panel view for this state: pilots filter, sort mode, both or neither."""
    params = {"source": SOURCE}
    labels = []
    panes = pilot_panes(agents) if pilots_on(state) else []
    if panes:  # with no pilot running, show everything instead of an empty panel
        params["filter"] = {"op": "in", "field": "pane_id", "values": panes}
    elif DEFAULT_SESSION:
        labels.append("all chats")  # the heading of this session reads "pilots" (herdr-pilots)
    if state.get("enabled"):
        label, sort = MODES[state.get("mode", "recent")]
        params["sort"] = sort
        labels.append(label)
    if state.get("pilot_panes", []) != panes:
        state["pilot_panes"] = panes
        save_state(state)
    if not labels and "filter" not in params:
        call("agent.view.clear", {"source": SOURCE})
        return
    params["label"] = ": ".join(labels) or "only"
    call("agent.view.set", params)


def clear_view():
    call("agent.view.clear", {"source": SOURCE})


# Same order as SORT: attention first (blocked/done), then status descending.
GROUP_RANK = {"blocked": 0, "done": 1, "working": 2, "unknown": 3, "idle": 4}
NO_AGENT_RANK = len(GROUP_RANK)


BLURB = {
    "recent": "tabs follow the agents order: done > working > idle",
    "ctx": "tabs follow the agents order: biggest context first",
}


def turn_on(state, mode):
    if not state.get("enabled"):
        state["saved_order"] = tabs_by_workspace()
    state["enabled"] = True
    state["mode"] = mode
    save_state(state)
    apply_view(state)
    resort_all(mode)
    notify(f"{mode}: on", BLURB[mode])


def toggle(state, mode):
    """Pressing the active mode's key turns off; another mode's key switches."""
    if state.get("enabled") and state.get("mode") == mode:
        turn_off(state)
    else:
        turn_on(state, mode)


def turn_off(state):
    state["enabled"] = False
    save_state(state)
    try:
        apply_view(state)
    except Exception:
        pass
    restore_order(state.get("saved_order", {}))
    state["saved_order"] = {}
    save_state(state)
    notify(f"{state.get('mode', 'recent')}: off", "tab order restored")


def restore_order(saved):
    live = tabs_by_workspace()
    for wid, tab_ids in saved.items():
        if wid not in live:
            continue
        present = [t for t in tab_ids if t in live[wid]]
        apply_order(wid, present)


def apply_order(workspace_id, desired):
    """Move tabs one at a time until the workspace's row matches `desired`."""
    current = [t["tab_id"] for t in call("tab.list", {"workspace_id": workspace_id})["tabs"]]
    for index, tab_id in enumerate(desired):
        if index >= len(current) or current[index] == tab_id:
            continue
        try:
            call("tab.move", {"tab_id": tab_id, "insert_index": index})
        except RuntimeError as err:
            # Hooks run concurrently; a tab closed or moved under us is not an error,
            # the next event re-sorts from fresh state.
            if "tab_not_found" in str(err):
                return
            raise
        current.remove(tab_id)
        current.insert(index, tab_id)


def desired_order(workspace_id, tabs, agents, mode="recent"):
    latest, ctx = {}, {}
    for agent in agents:
        if agent.get("workspace_id") != workspace_id:
            continue
        tid = agent["tab_id"]
        latest[tid] = max(latest.get(tid, 0), agent.get("state_change_seq") or 0)
        value = (agent.get("tokens") or {}).get(CTX_TOKEN)
        if value and value.isdigit():
            ctx[tid] = max(ctx.get(tid, 0), int(value))

    def key(item):
        position, tab = item
        tid, status = tab["tab_id"], tab.get("agent_status")
        if tid not in latest or status not in GROUP_RANK:
            return (1, NO_AGENT_RANK, 0, 0, position)
        recent = (GROUP_RANK[status], -latest[tid])
        if mode == "ctx":
            # Biggest context first; agents with no report sort after reported ones.
            return (0, -ctx.get(tid, -1)) + recent + (position,)
        return (0,) + recent + (0, position)

    return [tab["tab_id"] for _, tab in sorted(enumerate(tabs), key=key)]


def resort_all(mode="recent"):
    agents = call("agent.list")["agents"]
    for ws in call("workspace.list")["workspaces"]:
        wid = ws["workspace_id"]
        tabs = call("tab.list", {"workspace_id": wid})["tabs"]
        apply_order(wid, desired_order(wid, tabs, agents, mode))


def toggle_pilots(state):
    if not DEFAULT_SESSION:
        notify("pilots view", "only in the default session")
        return
    state["pilots"] = not state.get("pilots", True)
    save_state(state)
    apply_view(state)
    notify("pilots only" if state["pilots"] else "all chats", "Agents panel")


def on_event(state):
    if pilots_on(state):
        # A pilot started, stopped or was renamed: refresh the filter only when the set changed.
        agents = call("agent.list")["agents"]
        if pilot_panes(agents) != state.get("pilot_panes", []):
            apply_view(state, agents)
    if state.get("enabled"):
        resort_all(state.get("mode", "recent"))


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "status"
    state = load_state()
    if cmd == "toggle":
        toggle(state, "recent")
    elif cmd == "ctx":
        toggle(state, "ctx")
    elif cmd == "on":
        if not (state.get("enabled") and state.get("mode", "recent") == "recent"):
            turn_on(state, "recent")
    elif cmd == "off":
        if state.get("enabled"):
            turn_off(state)
    elif cmd == "pilots":
        toggle_pilots(state)
    elif cmd == "startup":
        state.pop("pilot_panes", None)
        apply_view(state)
    elif cmd in ("event", "resort"):
        on_event(state)
    elif cmd == "ctx-changed":
        # From ctx-statusline.py: only the ctx sort cares about context changes.
        if state.get("enabled") and state.get("mode") == "ctx":
            resort_all("ctx")
    elif cmd == "status":
        print(json.dumps({"enabled": state.get("enabled", False), "mode": state.get("mode", "recent"),
                          "pilots": pilots_on(state), "pilot_panes": state.get("pilot_panes", []),
                          "source": SOURCE, "socket": SOCKET, "state_file": STATE_FILE}))
    else:
        print(f"unknown command {cmd}", file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main()
