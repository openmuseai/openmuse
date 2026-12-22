import hashlib
import json
from pathlib import Path
import runpy
import tempfile
import unittest

module = runpy.run_path(str(Path(__file__).with_name('package-web-document-font.py')))


class DocumentFontTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name)
        self.source = self.app / 'source.otf'
        self.source.write_bytes(b'document')
        self.dest = self.app / 'build/web/assets/assets/fonts'
        self.dest.mkdir(parents=True)
        self.license = self.dest / 'OFL.txt'
        self.license.write_text('license')
        fonts = self.app / 'assets/fonts'
        fonts.mkdir(parents=True)
        (fonts / 'SOURCES.json').write_text(json.dumps({
            'OpenMuseWebHan-UI.otf': {
                'sourceSha256': hashlib.sha256(self.source.read_bytes()).hexdigest(),
                'license': 'OFL-1.1', 'licenseFile': self.license.name,
            }
        }))
        self.font = self.dest / module['FONT']

    def test_verified_copy_and_offline_reuse(self):
        module['package'](self.app, self.source)
        self.assertEqual(self.font.read_bytes(), self.source.read_bytes())
        self.source.unlink()
        module['package'](self.app, self.source)

    def test_corrupt_bytes_rejected(self):
        self.source.write_bytes(b'wrong')
        with self.assertRaisesRegex(ValueError, 'digest'):
            module['package'](self.app, self.source)
        self.assertFalse(self.font.exists())

    def test_license_even_on_cache_hit(self):
        module['package'](self.app, self.source)
        self.license.unlink()
        with self.assertRaisesRegex(ValueError, 'license'):
            module['package'](self.app, self.source)


if __name__ == '__main__':
    unittest.main()
