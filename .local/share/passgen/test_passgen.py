#!/usr/bin/env python3
"""Tests for ~/.local/bin/passgen. Run: python3 -I ~/.local/share/passgen/test_passgen.py"""
import collections, re, time, importlib.machinery, importlib.util, io, json, math, os, shutil, subprocess, sys, tempfile, unittest
from contextlib import redirect_stderr, redirect_stdout

BIN = os.path.expanduser('~/.local/bin/passgen')
loader = importlib.machinery.SourceFileLoader('passgen', BIN)
spec = importlib.util.spec_from_loader('passgen', loader)
pg = importlib.util.module_from_spec(spec); loader.exec_module(pg)
WORDS, DIGEST = pg.load_words()
WORDSET = set(WORDS)


def run(*args):
    return subprocess.run([sys.executable, '-I', BIN, *args], capture_output=True, text=True)


class Wordlist(unittest.TestCase):
    def test_pin_and_shape(self):
        self.assertEqual(DIGEST, pg.PINNED_SHA256)
        self.assertEqual(len(WORDS), 364324)
        self.assertTrue(all(4 <= len(w) <= 12 and w.isalpha() and w.islower() for w in WORDS))
        self.assertEqual(len(WORDSET), len(WORDS))

    def test_tampered_list_refused(self):
        d = tempfile.mkdtemp()
        try:
            p = os.path.join(d, 'w.txt')
            shutil.copy(pg.WORDLIST, p)
            with open(p, 'a') as f: f.write('zzzzextra\n')
            with self.assertRaises(SystemExit) as cm, redirect_stderr(io.StringIO()):
                pg.load_words(p)
            self.assertEqual(cm.exception.code, 3)
            with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
                pg.load_words(os.path.join(d, 'missing.txt'))
        finally:
            shutil.rmtree(d)


class Shape(unittest.TestCase):
    def test_separator_sets_exact(self):
        self.assertEqual(pg.DEFAULT_SEPS, [''] + list('0123456789') + ['-', '.'])
        self.assertEqual(pg.SHIFTED_SEPS, ['_'])

    def test_default_shape(self):
        for _ in range(2000):
            s = pg.generate(WORDS, 5, 'random', pg.DEFAULT_SEPS)
            self.assertTrue(set(s) <= set('abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.'), s)
            self.assertEqual(s, s.strip(), 'leading/trailing whitespace')
            self.assertTrue(s[0].isalpha() and s[-1].isalpha(), 'starts or ends on a separator')
            self.assertNotIn('  ', s)
            self.assertTrue(s.isascii() and s.isprintable())

    def test_words_come_from_list(self):
        for _ in range(500):
            s = pg.generate(WORDS, 5, 'lower', [' '])
            parts = s.split(' ')
            self.assertEqual(len(parts), 5)
            self.assertTrue(all(w in WORDSET for w in parts))

    def test_cases(self):
        seen = collections.Counter()
        for _ in range(600):
            for w in pg.generate(WORDS, 4, 'mixed', ['-']).split('-'):
                self.assertIn(w.lower(), WORDSET)
                seen['upper' if w.isupper() else 'cap' if w[0].isupper() else 'lower'] += 1
                self.assertIn(w, (w.lower(), w.capitalize(), w.upper()))
        self.assertTrue(all(seen[c] > 600 for c in ('lower', 'cap', 'upper')), seen)

    def test_random_case_never_all_lowercase(self):
        patterns = collections.Counter()
        for _ in range(31 * 300):
            ws = pg.generate(WORDS, 5, 'random', ['-']).split('-')
            for w in ws:
                self.assertIn(w, (w.lower(), w.capitalize()))
            pat = tuple(w[0].isupper() for w in ws)
            self.assertTrue(any(pat), 'all-lowercase pattern emitted')
            patterns[pat] += 1
        self.assertEqual(len(patterns), 31)                    # every non-empty pattern occurs
        exp = 300
        chi = sum((c - exp) ** 2 / exp for c in patterns.values())
        self.assertLess(chi, 70, patterns)                     # df=30, p(chi>70) < 0.0001
        for n in (1, 2, 3):
            for _ in range(200):
                self.assertTrue(any(w[0].isupper() for w in pg.generate(WORDS, n, 'random', ['-']).split('-')))
        for _ in range(300):
            self.assertFalse(any(w.isupper() for w in pg.generate(WORDS, 4, 'cap', ['-']).split('-')))

    def test_separator_distribution(self):
        cnt = collections.Counter()
        for _ in range(4000):
            s = pg.generate(WORDS, 2, 'lower', pg.DEFAULT_SEPS)
            mid = ''.join(ch for ch in s if not ch.isalpha())
            cnt[mid] += 1
        # every separator, including "none", shows up; chi-square against uniform
        self.assertEqual(set(cnt), set(pg.DEFAULT_SEPS))
        exp = 4000 / len(pg.DEFAULT_SEPS)
        chi = sum((cnt[s] - exp) ** 2 / exp for s in pg.DEFAULT_SEPS)
        self.assertLess(chi, 36, cnt)  # df=12, p(chi>36) < 0.001

    def test_suffix_and_fixed_sep(self):
        s = pg.generate(WORDS, 3, 'lower', ['.'], 'A1!')
        self.assertTrue(s.endswith('A1!'))
        self.assertEqual(s[:-3].count('.'), 2)


class Entropy(unittest.TestCase):
    def st(self, *a):
        r = run('--stats', '--json', *a)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout, '')
        return json.loads(r.stderr)

    def expected(self, n):
        bits = n * math.log2(364324) + math.log2(2 ** n - 1) + (n - 1) * math.log2(13)
        mean_len = sum(map(len, WORDS)) / len(WORDS)
        keys = n * mean_len + n * 2 ** (n - 1) / (2 ** n - 1) + (n - 1) * 12 / 13
        return bits, keys

    def test_default_bits(self):
        st = self.st()
        bits, keys = self.expected(5)
        self.assertAlmostEqual(st['bits'], bits, places=1)
        self.assertAlmostEqual(st['mean_keystrokes'], keys, places=0)
        self.assertGreaterEqual(st['bits'], 100)
        self.assertEqual((st['words'], st['case'], st['separators']), (5, 'random', 13))
        for n in (4, 6):
            self.assertAlmostEqual(self.st('-n', str(n))['bits'], self.expected(n)[0], places=1)

    def test_default_min_bits(self):
        self.assertEqual(run('-q', '-n', '4').returncode, 4)       # 88.9 bits < 100
        self.assertEqual(run('-q', '-n', '5').returncode, 0)

    def test_variants(self):
        self.assertAlmostEqual(self.st('--case', 'cap')['bits'], 5 * (math.log2(364324) + 1) + 4 * math.log2(13), places=1)
        self.assertAlmostEqual(self.st('--case', 'lower')['bits'], 5 * math.log2(364324) + 4 * math.log2(13), places=1)
        self.assertAlmostEqual(self.st('--shifted')['bits_per_gap'], math.log2(14), places=2)
        self.assertEqual(self.st('--sep', 'space', '-n', '6')['bits_per_gap'], 0)
        self.assertEqual(self.st('--suffix', 'A1!')['bits'], self.st()['bits'])

    def test_min_bits_refusal(self):
        r = run('--sep', 'none', '-q')
        self.assertEqual(r.returncode, 4)
        self.assertEqual(r.stdout, '')
        r = run('--sep', 'none', '-q', '--min-bits', '0')
        self.assertEqual(r.returncode, 0)
        self.assertTrue(r.stdout.strip().isalpha())
        self.assertFalse(r.stdout.strip().islower())

    def test_bad_args(self):
        self.assertNotEqual(run('--sep', 'ab').returncode, 0)
        self.assertNotEqual(run('--sep', 'x').returncode, 0)
        self.assertNotEqual(run('-n', '0').returncode, 0)
        self.assertNotEqual(run('--suffix', 'a b').returncode, 0)

    def test_stdout_is_only_the_passphrase(self):
        r = run()
        self.assertEqual(r.returncode, 0)
        self.assertEqual(r.stdout.count('\n'), 1)
        self.assertNotIn(r.stdout.strip(), r.stderr)
        self.assertIn(f"{self.expected(5)[0]:.1f} bits", r.stderr)
        r2 = run()
        self.assertNotEqual(r.stdout, r2.stdout)



class Serve(unittest.TestCase):
    """passgen --serve: the popup's helper."""
    def setUp(self):
        self.p = subprocess.Popen([sys.executable, '-I', BIN, '--serve'], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)

    def tearDown(self):
        if self.p.poll() is None:
            self.p.stdin.close(); self.p.wait(timeout=5)
        self.p.stdout.close(); self.p.stderr.close()

    def ask(self, line):
        self.p.stdin.write(line + '\n'); self.p.stdin.flush()
        return json.loads(self.p.stdout.readline())

    def test_counts_1_to_50_with_weak_flag(self):
        for n in range(1, 51):
            a = self.ask(str(n))
            self.assertEqual(a['words'], n)
            self.assertEqual(len(a['lengths']), n)
            self.assertEqual(a['weak'], a['bits'] < 100)
            self.assertEqual(a['min_words'], 5)
            words = [w.lower() for w in re.split(r'[^A-Za-z]+', a['passphrase'])]
            joined = ''.join(words)
            self.assertEqual(sum(a['lengths']), len(joined))
            pos = 0
            for L in a['lengths']:
                self.assertIn(joined[pos:pos + L], WORDSET); pos += L
            self.assertTrue(any(ch.isupper() for ch in a['passphrase']))
        self.assertTrue(self.ask('3')['weak'])
        self.assertFalse(self.ask('5')['weak'])

    def test_bad_requests_answer_errors(self):
        for bad in ('0', '51', 'x', '5; rm -rf'):
            self.assertIn('error', self.ask(bad))
        self.assertEqual(self.ask('6')['words'], 6)     # still serving

    def test_fast_after_start(self):
        self.ask('5')                                    # list loaded and verified once
        t = time.perf_counter()
        for i in range(200):
            self.ask(str(1 + i % 50))
        self.assertLess((time.perf_counter() - t) / 200, 0.005)

    def test_exits_on_eof_and_logs_nothing(self):
        self.ask('5')
        self.p.stdin.close()
        self.assertEqual(self.p.wait(timeout=5), 0)
        self.assertEqual(self.p.stderr.read(), '')


class Boundaries(unittest.TestCase):
    def test_boundaries_line_and_min_words(self):
        r = run('-q', '--boundaries')
        lines = r.stdout.split('\n')
        self.assertEqual(len(lines), 3)
        lengths = [int(x) for x in lines[1].split(',')]
        self.assertEqual(len(lengths), 5)
        self.assertEqual(sum(lengths), sum(ch.isalpha() for ch in lines[0]))
        st = json.loads(run('--stats', '--json').stderr)
        self.assertEqual((st['min_words'], st['min_bits']), (5, 100.0))

if __name__ == '__main__':
    unittest.main(verbosity=1)
