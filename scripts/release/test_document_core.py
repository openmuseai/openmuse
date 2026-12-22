import json
import tempfile
import unittest
from pathlib import Path

from document_core import FILES, digest, stage


class DocumentCoreTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.destination = self.root / 'output'
        self.files = {FILES['web'][0]: b'globalThis.muse_smart_document_wasm',
                      FILES['web'][1]: b'\0asm\x01\0\0\0'}
        for name, data in self.files.items():
            (self.root / name).write_bytes(data)
        self.lock()

    def lock(self):
        doc = json.dumps(dict(schema='openmuse.document-core/1', version='0.1.0',
                              revision='a' * 40, artifacts={'web': {
                                  name: digest(data) for name, data in self.files.items()
                              }})).encode()
        (self.root / 'manifest.json').write_bytes(doc)
        self.pin = digest(doc)

    def consume(self, version='0.1.0', platform='web'):
        stage(self.root, self.destination, platform, version, self.pin)

    def test_allowlist_excludes_source(self):
        (self.root / 'editor.dart').write_text('private')
        self.consume()
        self.assertEqual(set(p.name for p in self.destination.iterdir()), set(self.files))

    def test_reject_missing_tampered_or_linked_without_partial_output(self):
        wasm = self.root / FILES['web'][1]
        wasm.unlink()
        for mode in ['missing', 'tamper', 'link']:
            if mode == 'tamper':
                wasm.write_bytes(b'changed')
            if mode == 'link':
                wasm.rename(self.root / 'target')
                wasm.symlink_to('target')
            with self.subTest(mode=mode), self.assertRaises(ValueError):
                self.consume()
            self.assertFalse(self.destination.exists())

    def test_wrong_version_pin_and_target(self):
        with self.assertRaises(ValueError):
            self.consume(version='0.2.0')
        with self.assertRaises(ValueError):
            self.consume(platform='ios-arm64')
        self.pin = '0' * 64
        with self.assertRaises(ValueError):
            self.consume()
        self.assertFalse(self.destination.exists())

    def test_wrong_format_with_matching_sha(self):
        name = FILES['web'][1]
        self.files[name] = b'\x7fELF'
        (self.root / name).write_bytes(self.files[name])
        self.lock()
        with self.assertRaisesRegex(ValueError, 'Wrong DocumentCore format'):
            self.consume()
        self.assertFalse(self.destination.exists())
