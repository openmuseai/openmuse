import importlib.util
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location(
    'inputs', Path(__file__).with_name('verify-local-package-inputs.py'))
inputs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(inputs)


class LocalPackageInputsTests(unittest.TestCase):
    def test_hosted_path_package_is_not_a_filesystem_dependency(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / 'pubspec.yaml'
            p.write_text('dependencies:\n  path: ^1.9.1\n')
            self.assertEqual(inputs.inspect(p), [])

    def test_existing_directory_without_package_manifest_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'component').mkdir()
            p = root / 'pubspec.yaml'
            p.write_text('dependencies:\n  component:\n    path: ./component\n')
            self.assertEqual(inputs.inspect(p)[0]['reason'], 'package-manifest-missing')

    def test_quoted_sibling_path_resolves_from_consumer_not_cwd(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'app').mkdir()
            (root / 'component with spaces').mkdir()
            (root / 'component with spaces/pubspec.yaml').write_text('name: component\n')
            p = root / 'app/pubspec.yaml'
            p.write_text('dependencies:\n  component:\n    path: "../component with spaces" # pinned sibling\n')
            self.assertEqual(inputs.inspect(p), [])

    def test_missing_consumer_cannot_pass_as_no_dependencies(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(inputs.inspect(Path(directory) / 'pubspec.yaml')[0]['reason'],
                             'manifest-missing')

    def test_unclosed_quote_cannot_silently_skip_dependency(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / 'pubspec.yaml'
            p.write_text('dependencies:\n  component:\n    path: "../component\n')
            self.assertEqual(inputs.inspect(p)[0]['reason'], 'unclosed-path-quote')


if __name__ == '__main__':
    unittest.main()
