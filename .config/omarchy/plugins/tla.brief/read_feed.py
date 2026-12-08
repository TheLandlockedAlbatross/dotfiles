#!/usr/bin/env python3
"""Print every provider file in the brief feed directory as one JSON line.

{"files": {"<name>.json": "<raw text>"}, "dismissed": "<raw text>" | null, "skipped": ["<name>: reason"]}

The widget validates the text itself; this only lists and reads. Regular
files only (no symlinks), each capped, and the whole read capped, so a stray
or hostile file cannot make the shell swallow something huge. Creates the
directory 0700 when it is missing.
"""
import json
import os
import stat
import sys

MAX_FILE = 262144
MAX_TOTAL = 2 * 1024 * 1024
MAX_FILES = 64


def main():
    root = sys.argv[1]
    os.makedirs(root, mode=0o700, exist_ok=True)
    out = {"files": {}, "dismissed": None, "skipped": []}
    total = 0
    names = sorted(n for n in os.listdir(root) if n.endswith(".json") and not n.startswith("."))
    for name in names:
        path = os.path.join(root, name)
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not stat.S_ISREG(st.st_mode):
            out["skipped"].append(name + ": not a regular file")
            continue
        if st.st_size > MAX_FILE:
            out["skipped"].append(name + ": over %d bytes" % MAX_FILE)
            continue
        if name != "dismissed.json" and len(out["files"]) >= MAX_FILES:
            out["skipped"].append(name + ": too many provider files")
            continue
        if total + st.st_size > MAX_TOTAL:
            out["skipped"].append(name + ": feed over %d bytes" % MAX_TOTAL)
            continue
        try:
            fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
            with os.fdopen(fd, "rb") as fh:
                raw = fh.read(MAX_FILE + 1)
        except OSError as exc:
            out["skipped"].append("%s: %s" % (name, exc.strerror))
            continue
        if len(raw) > MAX_FILE:
            out["skipped"].append(name + ": over %d bytes" % MAX_FILE)
            continue
        total += len(raw)
        text = raw.decode("utf-8", errors="replace")
        if name == "dismissed.json":
            out["dismissed"] = text
        else:
            out["files"][name] = text
    sys.stdout.write(json.dumps(out) + "\n")


if __name__ == "__main__":
    main()
