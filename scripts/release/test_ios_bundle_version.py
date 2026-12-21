"""Exercise the exported iOS bundle gate, including its acceptance-app entry."""
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest


class BundleVersionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name) / 'Runner.app'
        (self.app / 'Frameworks/App.framework/flutter_assets').mkdir(parents=True)
        self.info = {
            'CFBundleShortVersionString': '2.3.4',
            'CFBundleVersion': '567',
            'NSPhotoLibraryUsageDescription': 'Attach photo',
            'NSMicrophoneUsageDescription': 'Record audio',
            'NSLocalNetworkUsageDescription': 'Connect a desktop',
        }

    def verify(self, *args):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info))
        return subprocess.run(
            [sys.executable, Path(__file__).with_name('verify-ios-bundle.py'), self.app, *args],
            capture_output=True, text=True, check=False,
        )

    def test_acceptance_and_store(self):
        for args in ((), ('--version', '2.3.4', '--build-number', '567')):
            result = self.verify(*args)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_missing_bundle_version(self):
        del self.info['CFBundleShortVersionString']
        self.assertIn('CFBundleShortVersionString', self.verify().stderr)

    def test_reject_invalid_metadata(self):
        for key, invalid in (
            ('CFBundleShortVersionString', ('', '$(FLUTTER_BUILD_NAME)', '2.3.x', 2)),
            ('CFBundleVersion', ('', '0', 567)),
        ):
            for value in invalid:
                with self.subTest(key=key, value=value):
                    old = self.info[key]
                    self.info[key] = value
                    result = self.verify()
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(key, result.stderr)
                    self.info[key] = old

    def test_store_rejects_wrong_version_or_build(self):
        for version, build, key in [('2.3.5', '567', 'CFBundleShortVersionString'),
                                    ('2.3.4', '568', 'CFBundleVersion')]:
            result = self.verify('--version', version, '--build-number', build)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(key, result.stderr)


if __name__ == '__main__':
    unittest.main()
