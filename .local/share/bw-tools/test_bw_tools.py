#!/usr/bin/env python3
"""Tests for bw-session, bw-save-login and bwagent's runtime files, against a fake
`bw` (never the real CLI or vault). Run: python3 -I ~/.local/share/bw-tools/test_bw_tools.py"""
import base64, importlib.machinery, importlib.util, io, json, os, shutil, stat, sys, tempfile, unittest
from contextlib import redirect_stdout
from unittest import mock

BIN = os.path.expanduser('~/.local/bin')
PW = 'Fake-Master-PW-9z'
PASSPHRASE = 'tesseract;quibble overcast7lantern'
FAKE_BW = r'''#!/usr/bin/env python3
import json, os, sys
log = os.environ['FAKE_BW_LOG']
stdin = sys.stdin.read() if sys.argv[1:3] == ['create', 'item'] else ''
with open(log, 'a') as f:
    f.write(json.dumps({'argv': sys.argv[1:], 'session': os.environ.get('BW_SESSION'), 'stdin': stdin,
                        'env_pw': os.environ.get('BW_UNLOCK_PW')}) + '\n')
a = sys.argv[1:]
if a[:1] == ['status']:
    print(json.dumps({'status': 'unlocked' if os.environ.get('BW_SESSION') == 'SESSKEY' else 'locked'}))
elif a[:1] == ['unlock']:
    print('SESSKEY' if os.environ.get('BW_UNLOCK_PW') == os.environ['FAKE_BW_EXPECT'] else '', end='')
    sys.exit(0 if os.environ.get('BW_UNLOCK_PW') == os.environ['FAKE_BW_EXPECT'] else 1)
elif a[:3] == ['get', 'template', 'item']:
    print(json.dumps({'type': 1, 'name': 'x', 'login': None, 'notes': 'n', 'fields': [], 'favorite': False}))
elif a[:3] == ['get', 'template', 'item.login']:
    print(json.dumps({'uris': [], 'username': 'u', 'password': 'p', 'totp': None}))
elif a[:2] == ['create', 'item']:
    import base64
    item = json.loads(base64.b64decode(stdin)); item['id'] = 'abcdef12-0000'
    print(json.dumps(item))
elif a[:2] == ['get', 'item']:
    print(json.dumps({'id': 'item-1', 'name': 'Bank', 'login': {'username': 'alice', 'password': 'site-pw'}}))
'''


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    m = importlib.util.module_from_spec(spec); loader.exec_module(m); return m


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.rt = os.path.join(self.tmp, 'runtime'); os.mkdir(self.rt, 0o700)
        fb = os.path.join(self.tmp, 'fakebin'); os.mkdir(fb)
        with open(os.path.join(fb, 'bw'), 'w') as f: f.write(FAKE_BW)
        os.chmod(os.path.join(fb, 'bw'), 0o755)
        self.log = os.path.join(self.tmp, 'bw.log')
        self.env = mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': self.rt, 'PATH': fb + ':' + os.environ['PATH'],
                                                'FAKE_BW_LOG': self.log, 'FAKE_BW_EXPECT': PW})
        self.env.start()
        self.bs = load('bw_session', os.path.join(BIN, 'bw-session'))
        self.bs.LEGACY = os.path.join(self.tmp, 'legacy_bw_session')
        self.bs.CRED_DIRS = [os.path.join(self.rt, 'bwagent'), os.path.join(self.tmp, 'tmp_bwagent')]

    def tearDown(self):
        self.env.stop(); shutil.rmtree(self.tmp)

    def calls(self):
        if not os.path.exists(self.log): return []
        with open(self.log) as f: return [json.loads(l) for l in f]

    def assert_never_on_argv(self, secret):
        for c in self.calls():
            self.assertFalse(any(secret in a for a in c['argv']), c['argv'])


class BwSession(Base):
    def test_unlock_writes_private_file_and_no_argv(self):
        with mock.patch('getpass.getpass', return_value=PW), mock.patch('sys.stdin') as si:
            si.isatty.return_value = True
            with redirect_stdout(io.StringIO()):
                self.assertEqual(self.bs.cmd_unlock(), 0)
        d, f = os.path.join(self.rt, 'bw'), os.path.join(self.rt, 'bw', 'session')
        self.assertEqual(stat.S_IMODE(os.stat(d).st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(os.stat(f).st_mode), 0o600)
        self.assertEqual(open(f).read().strip(), 'SESSKEY')
        self.assert_never_on_argv(PW)
        self.assertTrue(any(c['env_pw'] == PW for c in self.calls()))

    def test_wrong_password(self):
        with mock.patch('getpass.getpass', return_value='nope'), mock.patch('sys.stdin') as si:
            si.isatty.return_value = True
            with self.assertRaises(SystemExit), mock.patch('sys.stderr', io.StringIO()):
                self.bs.cmd_unlock()
        self.assertFalse(os.path.exists(self.bs.SESSION))

    def test_refuses_readable_session_file(self):
        self.bs.write_private(self.bs.SESSION, 'SESSKEY\n'); os.chmod(self.bs.SESSION, 0o644)
        with self.assertRaises(SystemExit), mock.patch('sys.stderr', io.StringIO()):
            self.bs.read_session()

    def test_loose_dir_is_tightened(self):
        os.mkdir(self.bs.DIR, 0o755); os.chmod(self.bs.DIR, 0o755)
        self.bs.write_private(self.bs.SESSION, 'SESSKEY\n')
        self.assertEqual(stat.S_IMODE(os.stat(self.bs.DIR).st_mode), 0o700)

    def test_symlink_dir_refused(self):
        os.symlink(self.tmp, self.bs.DIR)
        with self.assertRaises(SystemExit), mock.patch('sys.stderr', io.StringIO()):
            self.bs.private_dir(self.bs.DIR)

    def test_legacy_migrated_then_shredded(self):
        with open(self.bs.LEGACY, 'w') as f: f.write('SESSKEY\n')
        os.chmod(self.bs.LEGACY, 0o644)
        self.assertEqual(self.bs.read_session(), 'SESSKEY')
        self.assertFalse(os.path.exists(self.bs.LEGACY))
        self.assertEqual(stat.S_IMODE(os.stat(self.bs.SESSION).st_mode), 0o600)

    def test_lock_shreds_everything(self):
        self.bs.write_private(self.bs.SESSION, 'SESSKEY\n')
        for d in self.bs.CRED_DIRS:
            os.makedirs(d, 0o700, exist_ok=True)
            with open(os.path.join(d, 'bank.cred'), 'w') as f: f.write('u\np\n')
        with open(self.bs.LEGACY, 'w') as f: f.write('old\n')
        self.bs.cmd_lock(quiet=True)
        self.assertFalse(os.path.exists(self.bs.SESSION))
        self.assertFalse(os.path.exists(self.bs.LEGACY))
        for d in self.bs.CRED_DIRS:
            self.assertEqual(os.listdir(d), [])
        self.assertTrue(any(c['argv'] == ['lock'] for c in self.calls()))


class SaveLogin(Base):
    def run_save(self, session_unlocked):
        if session_unlocked:
            self.bs.write_private(self.bs.SESSION, 'SESSKEY\n')
        sl = load('bw_save_login', os.path.join(BIN, 'bw-save-login'))
        sl.bs = self.bs
        fifo = os.path.join(self.rt, 'f'); os.mkfifo(fifo, 0o600)
        pid = os.fork()
        if pid == 0:
            with open(fifo, 'w') as f: f.write(PASSPHRASE + '\n')
            os._exit(0)
        answers = iter(['Example site', 'alice', 'https://example.com'])
        out = io.StringIO()
        with mock.patch.object(sl, 'ask', side_effect=lambda *a, **k: next(answers)), \
             mock.patch('getpass.getpass', return_value=PW), \
             mock.patch.object(sys, 'argv', ['bw-save-login', '--password-fifo', fifo]), redirect_stdout(out):
            rc = sl.main()
        os.waitpid(pid, 0)
        return rc, out.getvalue()

    def check_created(self):
        create = [c for c in self.calls() if c['argv'][:2] == ['create', 'item']]
        self.assertEqual(len(create), 1)
        item = json.loads(base64.b64decode(create[0]['stdin']))
        self.assertEqual(item['login']['password'], PASSPHRASE)
        self.assertEqual(item['login']['username'], 'alice')
        self.assertEqual(item['login']['uris'][0]['uri'], 'https://example.com')
        self.assertEqual(item['name'], 'Example site')
        self.assert_never_on_argv(PASSPHRASE); self.assert_never_on_argv(PW)

    def test_save_with_existing_session(self):
        rc, out = self.run_save(True)
        self.assertEqual(rc, 0); self.check_created()
        self.assertNotIn(PASSPHRASE, out)
        self.assertFalse(any(c['argv'] == ['lock'] for c in self.calls()), 'must not lock a shared session')

    def test_save_unlocks_for_one_save_then_locks(self):
        rc, out = self.run_save(False)
        self.assertEqual(rc, 0); self.check_created()
        self.assertTrue(any(c['argv'] == ['lock'] for c in self.calls()))
        self.assertFalse(os.path.exists(self.bs.SESSION), 'one-off unlock must not leave a session file')

    def test_rejects_non_private_fifo(self):
        sl = load('bw_save_login', os.path.join(BIN, 'bw-save-login')); sl.bs = self.bs
        fifo = os.path.join(self.rt, 'g'); os.mkfifo(fifo, 0o644); os.chmod(fifo, 0o644)
        with mock.patch.object(sys, 'argv', ['x', '--password-fifo', fifo]), self.assertRaises(SystemExit), \
             mock.patch('sys.stderr', io.StringIO()):
            sl.read_password(sys.argv[1:])


class Bwagent(Base):
    def setUp(self):
        super().setUp()
        self.ba = load('bwagent', os.path.join(BIN, 'bwagent'))
        self.ba.bws = self.bs
        self.ba.RUN = os.path.join(self.tmp, 'tmp_bwagent')
        self.ba.SECRET = os.path.join(self.rt, 'bwagent')
        self.ba.LOG = os.path.join(self.ba.SECRET, 'bwagent.log')
        self.ba.BW_SESSION_FILE = self.bs.SESSION
        self.ba.CFG_DIR = os.path.join(self.tmp, 'cfg'); self.ba.CFG = os.path.join(self.ba.CFG_DIR, 'accounts.json')

    def test_run_dir_tightened(self):
        os.mkdir(self.ba.RUN, 0o755); os.chmod(self.ba.RUN, 0o755)
        self.ba.run_dir()
        self.assertEqual(stat.S_IMODE(os.stat(self.ba.RUN).st_mode), 0o700)

    def test_cred_goes_to_runtime_0600_even_over_old_file(self):
        self.bs.write_private(self.bs.SESSION, 'SESSKEY\n')
        os.makedirs(self.ba.SECRET, 0o700, exist_ok=True)
        p = self.ba.cred_path('bank')
        self.assertTrue(p.startswith(self.rt))
        with open(p, 'w') as f: f.write('old\n')
        os.chmod(p, 0o644)
        c = {'accounts': {'bank': {'bw_item': 'item-1', 'url': 'https://x'}}}
        with redirect_stdout(io.StringIO()):
            self.ba.cmd_cred(c, 'bank')
        self.assertEqual(stat.S_IMODE(os.stat(p).st_mode), 0o600)
        self.assertEqual(open(p).read(), 'alice\nsite-pw\n')
        log = open(self.ba.LOG).read()
        self.assertNotIn('site-pw', log)
        self.assertEqual(stat.S_IMODE(os.stat(self.ba.SECRET).st_mode), 0o700)

    def test_missing_session_message(self):
        out = io.StringIO()
        with redirect_stdout(out), self.assertRaises(SystemExit) as cm:
            self.ba.bw_env()
        self.assertEqual(cm.exception.code, 2)
        self.assertIn('bw-session unlock', out.getvalue())


if __name__ == '__main__':
    unittest.main(verbosity=1)
