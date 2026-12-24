import json
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

from flutter_release import PACKAGE, main, portable_registrant, release_assets


class PortableRegistrantTests(unittest.TestCase):
    def test_restore_on_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / 'package_config.json'
            original = b'{"configVersion":2,"packages":[]}\n'
            config.write_bytes(original)
            with self.assertRaisesRegex(RuntimeError, 'failed build'):
                with portable_registrant(config):
                    alias, = json.loads(config.read_bytes())['packages']
                    self.assertEqual(alias['name'], PACKAGE)
                    self.assertEqual(alias['rootUri'], 'flutter_build/')
                    raise RuntimeError('failed build')
            self.assertEqual(config.read_bytes(), original)

    def test_conflicting_package_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / 'package_config.json'
            original = json.dumps(dict(configVersion=2, packages=[dict(name=PACKAGE)]))
            config.write_text(original)
            with self.assertRaises(ValueError), portable_registrant(config):
                self.fail('conflicting package')
            self.assertEqual(config.read_text(), original)

    @patch('flutter_release.subprocess.run')
    @patch.dict('os.environ', {}, clear=True)
    def test_no_source_fallback(self, run):
        for version in (['--build-name=1.0.4'], ['--build-name', '1.0.4']):
            with self.assertRaisesRegex(ValueError, 'Missing DocumentCore'):
                main(['ipa', '--release', *version])
        run.assert_not_called()

    def test_slides_version_and_manifest_restored_on_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'pubspec.yaml'
            original = b'    - assets/bundled/slides-0.9.7.mcpb\n'
            path.write_bytes(original)
            with self.assertRaisesRegex(RuntimeError, 'build failed'):
                with release_assets(path, '1.0.4') as flags:
                    self.assertEqual(flags, ['--dart-define=OPENMUSE_SLIDES_098=true'])
                    self.assertEqual(path.read_bytes(), original.replace(b'0.9.7', b'0.9.8'))
                    raise RuntimeError('build failed')
            self.assertEqual(path.read_bytes(), original)
            with release_assets(path, '1.0.3') as flags:
                self.assertFalse(flags)
                self.assertEqual(path.read_bytes(), original)
            path.write_bytes(original * 2)
            with self.assertRaisesRegex(ValueError, 'Unexpected Slides'):
                with release_assets(path, '1.0.4'):
                    self.fail('Duplicate asset declarations')


class ReleaseAssetsTests(unittest.TestCase):
    def test_unpinned_javascript_is_rejected_without_editing_cache(self):
        from flutter_release import stage_highlighter
        with tempfile.TemporaryDirectory() as path:
            root = Path(path)
            source = root / 'assets/tree-sitter/web-tree-sitter.js'
            source.parent.mkdir(parents=True)
            data = b'changed\n//# sourceMappingURL=web-tree-sitter.js.map\n'
            source.write_bytes(data)
            package = {'name': 'duskmoon_highlight', 'rootUri': root.as_uri()}
            with self.assertRaisesRegex(ValueError, 'Recheck'):
                stage_highlighter(root / 'config.json', {'packages': [package]}, root / 'temp')
            self.assertEqual(source.read_bytes(), data)
            self.assertEqual(package['rootUri'], root.as_uri())

    @patch.dict('os.environ', {'OPENMUSE_LLVM_STRIP': '/ndk/llvm-strip'}, clear=True)
    @patch('flutter_release.subprocess.run')
    def test_android_release_supplies_strip_tool(self, run):
        from flutter_release import prepare_android_reader
        prepare_android_reader()
        self.assertEqual(run.call_args.args[0][-3:], ['--mobile-104', '--llvm-strip', '/ndk/llvm-strip'])
        self.assertTrue(run.call_args.kwargs['check'])
