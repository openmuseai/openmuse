#!/usr/bin/env python3
"""Check provenance for bind-mounted sources without widening Git trust."""
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    'linux_package', Path(__file__).resolve().parents[2] /
    'app/openmuse_linux/tool/package.py',
)
package = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(package)


class PackageProvenanceTest(unittest.TestCase):
    def test_mounted_source_records_identity_and_dirt_without_global_trust(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            repositories = [root / 'selected', root / 'unrelated']
            for source in repositories:
                subprocess.run(['git', 'init', '--quiet', str(source)], check=True)
                (source / 'source.txt').write_text('original\n')
                subprocess.run(['git', '-C', str(source), 'add', '.'], check=True)
                subprocess.run([
                    'git', '-C', str(source), '-c', 'user.name=Fixture',
                    '-c', 'user.email=fixture@example.invalid',
                    'commit', '--quiet', '-m', 'Fixture',
                ], check=True)
            selected = repositories[0]
            expected = package.run('git', '-C', str(selected), 'rev-parse', 'HEAD')
            global_config = root / 'global.config'
            global_config.write_text('[user]\n\tname = Fixture\n')
            before = global_config.read_bytes()
            with patch.dict(os.environ, {
                'GIT_TEST_ASSUME_DIFFERENT_OWNER': '1',
                'GIT_CONFIG_GLOBAL': str(global_config),
                'GIT_CONFIG_NOSYSTEM': '1',
                'GIT_CONFIG_COUNT': '0',
            }):
                self.assertEqual(package.git_metadata(selected), {
                    'commit': expected, 'workingTreeDirty': False,
                })
                (selected / 'source.txt').write_text('edited\n')
                self.assertEqual(package.git_metadata(selected), {
                    'commit': expected, 'workingTreeDirty': True,
                })
                for source in repositories:
                    rejected = subprocess.run(
                        ['git', '-C', str(source), 'rev-parse', 'HEAD'],
                        capture_output=True,
                    )
                    self.assertNotEqual(rejected.returncode, 0)
                self.assertEqual(global_config.read_bytes(), before)


if __name__ == '__main__':
    unittest.main()
