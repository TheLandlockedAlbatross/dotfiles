#!/usr/bin/env python3
"""Offline tests for guard-capture.sh: fake hyprctl, wl-paste and stock capture.sh.

Each run hands the guard a regular file as stdin and checks the shared file
offset afterwards: 0 means nothing read it. Dummy values only.
"""
import json, os, subprocess, tempfile, unittest

GUARD = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "guard-capture.sh")


class Guard(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        fb = os.path.join(self.d, "bin"); os.mkdir(fb)
        self.win = os.path.join(self.d, "win.json")
        self.types = os.path.join(self.d, "types")
        self.ran = os.path.join(self.d, "stock-ran")
        self.hypr_rc = os.path.join(self.d, "hypr-rc")
        open(self.hypr_rc, "w").write("0")
        def script(path, body):
            with open(path, "w") as f: f.write("#!/bin/bash\n" + body)
            os.chmod(path, 0o755)
        script(os.path.join(fb, "hyprctl"), 'cat %s; exit $(cat %s)\n' % (self.win, self.hypr_rc))
        script(os.path.join(fb, "wl-paste"), 'cat %s\n' % self.types)
        stock_dir = os.path.join(self.d, "omarchy", "shell", "plugins", "clipboard"); os.makedirs(stock_dir)
        # The fake stock capture reads stdin like the real one and records its args.
        script(os.path.join(stock_dir, "capture.sh"), 'printf "%%s\\n" "$*" > %s; cat >/dev/null\n' % self.ran)
        self.conf = os.path.join(self.d, "guarded.conf")
        open(self.conf, "w").write("# comment\nBitwarden\n  KeePassXC  # trailing\n")
        self.env = dict(os.environ, PATH=fb + ":" + os.environ["PATH"],
                        OMARCHY_PATH=os.path.join(self.d, "omarchy"), TLA_CLIPBOARD_GUARD_CONF=self.conf)
        self.env.pop("CLIPBOARD_STATE", None)

    def run_guard(self, cls="firefox", initial=None, types="text/plain\n", args=("text",), **env):
        json.dump({"class": cls, "initialClass": initial if initial is not None else cls}, open(self.win, "w"))
        open(self.types, "w").write(types)
        payload = os.path.join(self.d, "payload")
        open(payload, "w").write("dummy-value-123")
        with open(payload, "rb") as stdin:
            r = subprocess.run(["bash", GUARD, *args], stdin=stdin, env=dict(self.env, **env),
                               capture_output=True, timeout=10)
            offset = os.lseek(stdin.fileno(), 0, os.SEEK_CUR)
        ran = os.path.exists(self.ran)
        if ran: os.unlink(self.ran)
        return r, offset, ran

    def assertBlocked(self, res):
        r, offset, ran = res
        self.assertEqual(r.returncode, 0)
        self.assertFalse(ran, "stock capture ran")
        self.assertEqual(offset, 0, "stdin was read")
        self.assertEqual(r.stdout, b"")

    def test_other_app_passes_through_with_args(self):
        r, offset, ran = self.run_guard("firefox", args=("image/png",))
        self.assertTrue(ran)
        self.assertGreater(offset, 0)

    def test_bitwarden_blocked_case_insensitive(self):
        self.assertBlocked(self.run_guard("bitwarden"))
        self.assertBlocked(self.run_guard("BITWARDEN"))

    def test_initial_class_matches(self):
        self.assertBlocked(self.run_guard("something", initial="Bitwarden"))

    def test_conf_whitespace_and_comments(self):
        self.assertBlocked(self.run_guard("keepassxc"))
        r, offset, ran = self.run_guard("comment")
        self.assertTrue(ran)

    def test_hint_blocks_any_app(self):
        self.assertBlocked(self.run_guard("firefox", types="text/plain\nx-kde-passwordManagerHint\n"))

    def test_sensitive_state_blocks(self):
        self.assertBlocked(self.run_guard("firefox", CLIPBOARD_STATE="sensitive"))

    def test_non_data_states_block_data_passes(self):
        for state in ("nil", "clear", "something-new"):
            self.assertBlocked(self.run_guard("firefox", CLIPBOARD_STATE=state))
        r, offset, ran = self.run_guard("firefox", CLIPBOARD_STATE="data")
        self.assertTrue(ran)

    def test_hyprctl_failure_fails_closed(self):
        open(self.hypr_rc, "w").write("1")
        self.assertBlocked(self.run_guard("firefox"))

    def test_missing_conf_defaults_to_bitwarden(self):
        self.assertBlocked(self.run_guard("Bitwarden", TLA_CLIPBOARD_GUARD_CONF=os.path.join(self.d, "nope")))
        r, offset, ran = self.run_guard("keepassxc", TLA_CLIPBOARD_GUARD_CONF=os.path.join(self.d, "nope"))
        self.assertTrue(ran)

    def test_no_focused_window_records(self):
        r, offset, ran = self.run_guard("", initial="")
        self.assertTrue(ran)

    def test_missing_stock_does_not_read(self):
        res = self.run_guard("firefox", OMARCHY_PATH=os.path.join(self.d, "gone"))
        self.assertBlocked(res)
        self.assertIn(b"stock capture.sh not found", res[0].stderr)


if __name__ == "__main__":
    unittest.main(verbosity=1)
