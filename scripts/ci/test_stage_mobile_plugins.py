import hashlib
from pathlib import Path
import tempfile
import unittest

from stage_mobile_plugins import stage_slides


class SlidesTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.source = self.root / 'approved.mcpb'
        self.source.write_bytes(b'approved')
        self.digest = hashlib.sha256(self.source.read_bytes()).hexdigest()
        self.target = self.root / 'assets/slides.mcpb'

    def test_repeatable(self):
        for _ in range(2):
            stage_slides(self.source, self.target, self.digest)
            self.assertEqual(self.target.read_bytes(), b'approved')

    def test_corrupt_bundle_preserves_installed_version(self):
        stage_slides(self.source, self.target, self.digest)
        self.source.write_bytes(b'corrupt')
        with self.assertRaisesRegex(ValueError, 'checksum'):
            stage_slides(self.source, self.target, self.digest)
        self.assertEqual(self.target.read_bytes(), b'approved')
        self.assertEqual(list(self.target.parent.iterdir()), [self.target])

    def test_refuse_linked_parent(self):
        self.target.parent.symlink_to(self.root, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, 'Linked'):
            stage_slides(self.source, self.target, self.digest)
        self.assertFalse(self.target.exists())

    def test_refuse_linked_input(self):
        link = self.root / 'link'
        link.symlink_to(self.source)
        with self.assertRaisesRegex(ValueError, 'regular'):
            stage_slides(link, self.target, self.digest)
        self.assertFalse(self.target.exists())


if __name__ == '__main__':
    unittest.main()
