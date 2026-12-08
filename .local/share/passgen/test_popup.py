#!/usr/bin/env python3
"""Tests for the passphrase popup (shell plugin tla.passgen) and passgen-copy's
handoff mode. Offline: no shell needed. Run: python3 -I ~/.local/share/passgen/test_popup.py
The live checks (open time, wheel latency, coalescing, screen-share exclusion)
need the running shell and are run through the plugin's IPC hooks; see the
plugin header."""
import json, os, re, shutil, subprocess, tempfile, time, unittest

PLUGIN = os.path.expanduser('~/.config/omarchy/plugins/tla.passgen')
QML = open(os.path.join(PLUGIN, 'Passgen.qml')).read()
COPY = os.path.expanduser('~/.local/bin/passgen-copy')

NODE = r'''
const fs = require('fs');
const src = fs.readFileSync(process.argv[1], 'utf8').replace(/^\.pragma library\s*$/m, '');
const build = new Function(src + '; return build;')();
const cases = JSON.parse(fs.readFileSync(0, 'utf8'));
console.log(JSON.stringify(cases.map(c => build(c[0], c[1]))));
'''


def tokens(cases):
    r = subprocess.run(['node', '-e', NODE, os.path.join(PLUGIN, 'Tokens.js')], input=json.dumps(cases),
                       capture_output=True, text=True, check=True)
    return json.loads(r.stdout)


class Tokens(unittest.TestCase):
    def test_separators_and_none_gaps(self):
        [t] = tokens([['Alpha7betaGamma.delta', [5, 4, 5, 5]]])
        self.assertEqual([(x['kind'], x['text']) for x in t],
                         [('word', 'Alpha'), ('sep', '7'), ('word', 'beta'), ('none', ''),
                          ('word', 'Gamma'), ('sep', '.'), ('word', 'delta')])
        self.assertEqual([x['index'] for x in t if x['kind'] == 'word'], [0, 1, 2, 3])

    def test_round_trip_rebuilds_the_string(self):
        cases = [['Word', [4]], ['aaaa-bbbb0cccc', [4, 4, 4]], ['AaaaBbbb', [4, 4]]]
        for (pw, _), t in zip(cases, tokens(cases)):
            self.assertEqual(''.join(x['text'] for x in t), pw)

    def test_bad_lengths_fall_back_to_one_word(self):
        [t] = tokens([['abcd', [9]]])
        self.assertEqual(t, [{'kind': 'word', 'text': 'abcd', 'index': 0}])


class PluginRules(unittest.TestCase):
    def test_manifest(self):
        m = json.load(open(os.path.join(PLUGIN, 'manifest.json')))
        self.assertEqual((m['id'], m['kinds'], m['entryPoints']['overlay']), ('tla.passgen', ['overlay'], 'Passgen.qml'))

    def test_namespace_matches_layer_rule(self):
        self.assertIn('WlrLayershell.namespace: "tla-passgen"', QML)
        conf = open(os.path.expanduser('~/.config/hypr/conf.d/60-bitwarden.conf')).read()
        self.assertRegex(conf, r'(?m)^layerrule = no_screen_share on, match:namespace \^\(tla-passgen\)\$$')

    def test_no_secret_in_argv_env_or_logs(self):
        for m in re.finditer(r'command\s*[:=]\s*(\[[^\]]*\])', QML):
            self.assertNotIn('passphrase', m.group(1))
            self.assertNotIn('handoff', m.group(1))
        self.assertNotRegex(QML, r'console\.(log|warn|error|info)')
        self.assertNotRegex(QML, r'\benvironment\s*:')   # Process.environment never set
        self.assertNotRegex(QML, r'setText\([^)]*passphrase')

    def test_every_text_is_plain(self):
        texts = len(re.findall(r'\bText \{', QML))
        self.assertEqual(texts, len(re.findall(r'textFormat: Text\.PlainText', QML)))

    def test_limits_and_close_clears(self):
        self.assertIn('readonly property int minCount: 1', QML)
        self.assertIn('readonly property int maxCount: 50', QML)
        close = re.search(r'    function close\(\) \{(.*?)\n    \}', QML, re.S).group(1)
        for line in ('core.stopHelper()', 'core.passphrase = ""', 'core.tokens = []', 'core.capture = ""'):
            self.assertIn(line, close)

    def test_ipc_never_returns_the_passphrase(self):
        ipc = QML[QML.index('IpcHandler {'):QML.index('// ------------------------------------------------------------ surface')]
        self.assertNotRegex(ipc, r'core\.(passphrase|handoffText|tokens)')
        self.assertIn('enabled: core.testHooks', ipc)
        self.assertIn('Quickshell.env("PASSGEN_POPUP_TEST") === "1"', QML)

    def test_root_exposes_only_open_close_toggle(self):
        # `omarchy-shell shell call` reaches functions on the root item only.
        depth, root_funcs = 0, []
        for line in QML[QML.index('Item {\n  id: root'):].splitlines():
            if depth == 1:
                m = re.match(r'\s*function (\w+)', line)
                if m: root_funcs.append(m.group(1))
            depth += line.count('{') - line.count('}')
        self.assertEqual(root_funcs, ['open', 'close', 'toggle'])

    def test_secret_drawn_only_after_capture_check(self):
        self.assertIn('readonly property bool showSecret: capture === "safe" && tokens.length > 0', QML)
        self.assertIn('model: core.showSecret ? core.tokens : []', QML)
        self.assertIn('visible: core.showSecret', QML)


class CopyHandoff(unittest.TestCase):
    """passgen-copy --stdin against fake wl-copy / notify-send on PATH."""
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        fb = os.path.join(self.tmp, 'bin'); os.mkdir(fb)
        self.log = os.path.join(self.tmp, 'log')
        stub = '#!/bin/bash\nprintf "%s ARGV:%s STDIN:%s\\n" "$(basename "$0")" "$*" "$( [ -t 0 ] || timeout 1 cat )" >> "' + self.log + '"\n'
        for name in ('wl-copy', 'notify-send', 'omarchy-shell', 'gdbus'):
            with open(os.path.join(fb, name), 'w') as f: f.write(stub)
            os.chmod(os.path.join(fb, name), 0o755)
        with open(os.path.join(fb, 'wl-paste'), 'w') as f: f.write('#!/bin/bash\nexit 1\n')
        os.chmod(os.path.join(fb, 'wl-paste'), 0o755)
        self.env = dict(os.environ, PATH=fb + ':' + os.environ['PATH'], PASSGEN_CLEAR_SECONDS='1',
                        PASSGEN_TOAST_SECONDS='1', XDG_RUNTIME_DIR=self.tmp)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def test_stdin_handoff_detaches_and_keeps_secret_off_argv(self):
        secret = 'Throwaway7passphrase.Never-used'
        r = subprocess.run([COPY, '--stdin'], input=secret + '\n', text=True, env=self.env, timeout=10)
        self.assertEqual(r.returncode, 0)
        for _ in range(60):
            if os.path.exists(self.log) and 'notify-send' in open(self.log).read():
                break
            subprocess.run(['sleep', '0.1'])
        subprocess.run(['sleep', '2.5'])
        log = open(self.log).read()
        copies = [l for l in log.splitlines() if l.startswith('wl-copy ARGV:--sensitive')]
        self.assertEqual(len(copies), 1, log)
        self.assertIn('STDIN:' + secret, copies[0])
        for line in log.splitlines():
            self.assertNotIn(secret, line.split(' STDIN:')[0], 'passphrase reached an argv')
        note = [l for l in log.splitlines() if l.startswith('notify-send')][0]
        self.assertIn('-u low -t 1000', note)
        self.assertNotIn(secret, note)
        self.assertIn('omarchy-shell ARGV:-q notifications dismiss Passphrase copied', log)



CHECK = os.path.expanduser('~/.local/bin/passgen-capture-check')


def sh(*a, **k):
    return subprocess.run(list(a), capture_output=True, text=True, timeout=15, **k)


def popup_layer():
    for mon in json.loads(sh('hyprctl', 'layers', '-j').stdout or '{}').values():
        for level in mon.get('levels', {}).values():
            for l in level:
                if l.get('namespace') == 'tla-passgen':
                    return l
    return None


def all_black(x, y, w, h):
    r = subprocess.run(['grim', '-g', f'{x},{y} {w}x{h}', '-t', 'ppm', '-'], capture_output=True, timeout=10)
    data = r.stdout.split(b'\n', 3)[3]
    return data.count(0) == len(data)


@unittest.skipUnless(os.environ.get('PASSGEN_LIVE') == '1', 'live: needs the running shell; opens the popup (PASSGEN_LIVE=1)')
class LiveCapture(unittest.TestCase):
    """Regression for audit finding 3: every open must capture solid black."""
    def tearDown(self):
        sh('omarchy-shell', 'shell', 'hide', 'tla.passgen')

    def open_fresh(self):
        sh('omarchy-shell', 'shell', 'hide', 'tla.passgen')
        time.sleep(0.4)
        self.assertEqual(sh('omarchy-shell', 'shell', 'summon', 'tla.passgen', '{}').stdout.strip(), 'ok')
        for _ in range(40):
            l = popup_layer()
            if l: return l
            time.sleep(0.05)
        self.fail('popup layer never mapped')

    def test_every_reopen_is_black(self):
        # A capture only counts when the layer exists before and after it: if
        # the popup was closed meanwhile (Esc, a click), grim sees the desktop.
        checked = 0
        for _ in range(6):
            l = self.open_fresh()
            time.sleep(0.6)
            x, y, w, h = l['x'], l['y'], l['w'], l['h']
            before = popup_layer()
            card = all_black(x + w // 2 - 300, y + h // 2 - 150, 600, 300)
            scrim = all_black(x + 4, y + 4, 64, 64)
            if not (before and popup_layer()):
                continue
            self.assertTrue(card, 'card capturable while the popup is open')
            self.assertTrue(scrim, 'scrim capturable while the popup is open')
            self.assertEqual(sh(CHECK).returncode, 0)
            checked += 1
            if checked == 3:
                break
        self.assertGreaterEqual(checked, 1, 'popup closed before any capture could be checked')

    def test_checker_detects_an_unprotected_layer(self):
        self.assertEqual(sh(CHECK, '--namespace', 'omarchy-bar').returncode, 1)

    def test_internals_unreachable_over_shell_call(self):
        for m in ('handleAnswer', 'copy', 'setWords', 'checkDone', 'startCheck', 'forget', 'request', 'core'):
            self.assertEqual(sh('omarchy-shell', 'shell', 'call', 'tla.passgen', m, '{}').stdout.strip(), 'unknown', m)

    def test_hooks_state_when_enabled(self):
        st = sh('omarchy-shell', 'tla.passgen', 'state')
        if 'Target not found' in st.stdout + st.stderr:
            self.skipTest('test hooks off (shell not started with PASSGEN_POPUP_TEST=1)')
        self.open_fresh()
        time.sleep(0.8)
        s = json.loads(sh('omarchy-shell', 'tla.passgen', 'state').stdout)
        self.assertNotIn('length', s)
        self.assertEqual((s['capture'], s['shown']), ('safe', True))

if __name__ == '__main__':
    unittest.main(verbosity=1)
