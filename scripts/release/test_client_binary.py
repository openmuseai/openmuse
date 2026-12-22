import io
import json
from pathlib import Path
import tempfile
import unittest
import zipfile

import client_binary as binary


class HandoffTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.dest = self.root / 'received'
        self.bundle = self.root / 'input'
        self.app = self.bundle / 'web'
        self.app.mkdir(parents=True)
        (self.app / 'index.html').write_text('<html></html>')
        (self.app / 'main.dart.js').write_text('main()')
        (self.app / 'assets').mkdir()
        (self.app / 'assets/muse_smart_document_bg.wasm').write_bytes(b'\0asm')
        self.source = dict(client='a' * 40, document='b' * 40)
        self.options = dict(target='web', channel='local', version='1.0.4', build='1', purpose='validation')
        self.receipt = self.bundle / 'receipt.json'
        self.receipt.write_text(json.dumps(dict(schema=1, **self.source, **self.options,
                                               payloadSha256=binary.inventory('web', self.app))))
        self.pin = binary.sha(self.receipt.read_bytes())

    def receive(self, **changes):
        args = dict(**self.options, source=self.source, pin=self.pin)
        args.update(changes)
        binary.consume(self.bundle, self.dest, **args)

    def reject(self, **changes):
        with self.assertRaises(ValueError):
            self.receive(**changes)
        self.assertFalse(self.dest.exists())

    def test_immutable_delivery(self):
        self.receive()
        self.assertEqual(binary.inventory('web', self.dest), binary.inventory('web', self.app))
        with self.assertRaises(ValueError):
            self.receive()

    def test_wrong_identity(self):
        for key, value in [('version', '1.0.3'), ('build', '2'), ('channel', 'cn'), ('target', 'macos'),
                           ('purpose', 'distribution'), ('pin', '0' * 64)]:
            with self.subTest(key=key):
                self.reject(**{key: value})
        for key in self.source:
            self.reject(source={**self.source, key: 'c' * 40})

    def test_pinned_receipt(self):
        self.receipt.write_bytes(self.receipt.read_bytes() + b' ')
        self.reject()

    def test_modified_content(self):
        (self.app / 'main.dart.js').write_bytes(b'modified()')
        self.reject()

    def test_untrusted_sidecar(self):
        (self.bundle / 'extra').write_text('unexpected')
        self.reject()

    def test_source_and_intermediate(self):
        for name in ['private.dart', 'source.js.map', 'app.dill', 'kernel_blob.bin', 'pubspec.yaml']:
            with self.subTest(name=name):
                (self.app / name).touch()
                with self.assertRaisesRegex(ValueError, 'intermediate'):
                    binary.inventory('web', self.app)
                (self.app / name).unlink()

    def test_nested_sources_and_traversal(self):
        for name in ('../escape', '/absolute', 'private.dart', 'a/../../b'):
            buf = io.BytesIO()
            with zipfile.ZipFile(buf, 'w') as z:
                z.writestr(name, b'data')
            with self.assertRaises(ValueError):
                binary.inspect_bytes('asset', buf.getvalue(), [4096])

    def test_symlink_and_output_inside_input(self):
        (self.app / 'external').symlink_to(self.receipt)
        self.reject()
        (self.app / 'external').unlink()
        self.dest = self.bundle / 'received'
        self.reject()

    def test_resource_collision_scope(self):
        seen = set()
        binary.validate_name('res/a.xml', seen, True)
        binary.validate_name('res/A.xml', seen, True)
        with self.assertRaises(ValueError):
            binary.validate_name('res/a.xml', seen, True)
        binary.validate_name('lib/a.so', seen, True)
        with self.assertRaises(ValueError):
            binary.validate_name('lib/A.so', seen, True)

    def test_disguised_kernel(self):
        with self.assertRaisesRegex(ValueError, 'kernel'):
            binary.inspect_bytes('asset', bytes.fromhex('90abcdef'), [32])

    def test_source_map(self):
        binary.inspect_bytes('flutter.js', b'//# sourceMappingURL=flutter.js.map', [512])
        for location in [b'data:application/json;base64,e30=', b'https://example.invalid/source']:
            with self.assertRaisesRegex(ValueError, 'source map'):
                binary.inspect_bytes('component.js', b'//# sourceMappingURL=' + location, [512])

    def test_missing_native_input(self):
        for target in binary.CHANNELS:
            with self.assertRaises(ValueError):
                binary.check_layout(target, {})


if __name__ == '__main__':
    unittest.main()
