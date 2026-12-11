#!/usr/bin/env python3
"""Exercise real Git CRLF conversion and strict frontend artifact verification."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
ASSETS = 'packages/openmuse_remote_agent_frontend/assets/'


class CanonicalFrontendCheckoutTest(unittest.TestCase):
    def test_windows_checkout_keeps_pinned_bytes_and_rejects_tampering(self):
        manifest = json.loads((ROOT / ASSETS / 'provenance.json').read_text(encoding='utf-8'))
        names = list(dict.fromkeys([
            '.gitattributes', 'scripts/ci/verify-dsh-frontend.py',
            'third_party/dsh/package-lock.json',
            *[ASSETS + n for n in [*manifest['artifacts'], 'provenance.json']],
            *manifest['sourceInputs'],
        ]))
        with tempfile.TemporaryDirectory(prefix='muse-dsh-checkout-') as temporary:
            # checkout-index exercises the current repository attributes without
            # changing the user's index, configuration, branch or worktree.
            subprocess.run([
                'git', '-c', 'core.autocrlf=true', 'checkout-index', '--force',
                '--prefix=' + Path(temporary).as_posix() + '/', *names,
            ], cwd=ROOT, check=True, capture_output=True)
            checkout = Path(temporary)
            for name in [*manifest['sourceInputs'], 'third_party/dsh/package-lock.json',
                         *[ASSETS + n for n in manifest['artifacts']]]:
                self.assertEqual((checkout / name).read_bytes(), (ROOT / name).read_bytes(), name)
            verifier = [sys.executable, str(checkout / 'scripts/ci/verify-dsh-frontend.py')]
            result = subprocess.run(verifier, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            target = checkout / ASSETS / 'entry.js'
            target.write_bytes(target.read_bytes() + b'\n// fixture tampering\n')
            result = subprocess.run(verifier, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('artifact mismatch: entry.js', result.stdout + result.stderr)


if __name__ == '__main__':
    unittest.main()
