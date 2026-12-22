#!/usr/bin/env python3
"""Exercise private composition from an empty Client checkout."""
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import tarfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location(
    'smart_document_bootstrap', Path(__file__).with_name('prepare-smart-document.py')
)
bootstrap = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(bootstrap)


class SmartDocumentBootstrapTest(unittest.TestCase):
    def test_archive_rejects_traversal_and_links_before_writing(self):
        for name, kind in [('../outside', tarfile.REGTYPE),
                           ('plugins/link', tarfile.SYMTYPE),
                           ('C:/outside', tarfile.REGTYPE),
                           ('plugins/link', tarfile.LNKTYPE)]:
            with tempfile.TemporaryDirectory() as temporary:
                output = Path(temporary)
                data = io.BytesIO()
                with tarfile.open(fileobj=data, mode='w') as archive:
                    good = tarfile.TarInfo('plugins/good')
                    archive.addfile(good, io.BytesIO())
                    unsafe = tarfile.TarInfo(name)
                    unsafe.type = kind
                    unsafe.linkname = '../outside'
                    archive.addfile(unsafe, io.BytesIO())
                data.seek(0)
                with tarfile.open(fileobj=data) as archive:
                    with self.assertRaisesRegex(ValueError, 'Unsafe'):
                        bootstrap.unpack_sources(archive, output)
                self.assertEqual(list(output.iterdir()), [])

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        root = Path(self.temporary.name)
        self.client = root / 'Muse-Client'
        self.source = root / 'private'
        self.client.mkdir()
        (self.client / 'config').mkdir()
        self.source.mkdir()
        subprocess.run(['git', 'init', '--quiet', '--initial-branch=test-source', str(self.source)], check=True)
        for package in bootstrap.PACKAGE_DIRS:
            path = self.source / package
            path.mkdir(parents=True)
            (path / 'pubspec.yaml').write_text('name: fixture\n')
        subprocess.run(['git', '-C', str(self.source), 'add', '.'], check=True)
        subprocess.run([
            'git', '-C', str(self.source), '-c', 'user.name=Fixture',
            '-c', 'user.email=fixture@example.invalid', 'commit', '--quiet', '-m', 'Fixture',
        ], check=True)
        self.commit = subprocess.check_output(
            ['git', '-C', str(self.source), 'rev-parse', 'HEAD'], text=True
        ).strip()
        identity = {'repository': 'openmuseai/smartDocument', 'commit': self.commit}
        (self.client / 'config/smart-document-source.json').write_text(json.dumps(identity))
        self.cache = self.client / '.private-components'
        for name, value in [('ROOT', self.client), ('COMPONENT_CACHE', self.cache)]:
            context = patch.object(bootstrap, name, value)
            context.start()
            self.addCleanup(context.stop)

    def test_empty_checkout_materializes_both_packages_and_can_repeat(self):
        bootstrap.stage(self.source)
        bootstrap.stage(self.source)
        for package in bootstrap.PACKAGE_DIRS:
            self.assertEqual((self.client / package / 'pubspec.yaml').read_text(), 'name: fixture\n')

    def test_extra_source_blocks_both_packages_without_overwriting_local_work(self):
        package = self.client / bootstrap.PACKAGE_DIRS[1]
        (package / 'lib').mkdir(parents=True)
        (package / 'pubspec.yaml').write_text('name: fixture\n')
        extra = package / 'lib' / 'stale.dart'
        extra.write_text('class Stale {}\n')
        with self.assertRaisesRegex(ValueError, 'differs from pin'):
            bootstrap.stage(self.source)
        self.assertFalse((self.client / bootstrap.PACKAGE_DIRS[0]).exists())
        self.assertEqual(extra.read_text(), 'class Stale {}\n')

    def test_generated_flutter_state_survives_repeated_staging(self):
        bootstrap.stage(self.source)
        package = self.client / bootstrap.PACKAGE_DIRS[0]
        for name in ['.dart_tool', 'build']:
            (package / name).mkdir()
            (package / name / 'output').write_text('generated')
        bootstrap.stage(self.source)
        self.assertEqual((package / 'build' / 'output').read_text(), 'generated')

    def test_link_to_identical_file_is_not_an_owned_source(self):
        bootstrap.stage(self.source)
        relative = bootstrap.PACKAGE_DIRS[0] / 'pubspec.yaml'
        current = self.client / relative
        current.unlink()
        try:
            current.symlink_to(self.source / relative)
        except OSError as error:
            self.skipTest(str(error))
        with self.assertRaisesRegex(ValueError, 'differs from pin'):
            bootstrap.stage(self.source)
        self.assertTrue(current.is_symlink())

    def test_linked_parent_is_rejected_before_any_write(self):
        package = bootstrap.PACKAGE_DIRS[1]
        outside = self.client.parent / 'unrelated'
        outside.mkdir()
        try:
            (self.client / package.parent).symlink_to(outside, target_is_directory=True)
        except OSError as error:
            self.skipTest(str(error))
        with self.assertRaisesRegex(ValueError, 'linked'):
            bootstrap.stage(self.source)
        self.assertEqual(list(outside.iterdir()), [])
        self.assertFalse((self.client / bootstrap.PACKAGE_DIRS[0]).exists())

    def test_missing_explicit_source_is_not_created(self):
        missing = self.source.parent / 'missing'
        with self.assertRaisesRegex(ValueError, 'Clone the private'):
            bootstrap.stage(missing, fetch=True)
        self.assertFalse(missing.exists())

    def test_bind_mounted_checkout_with_different_owner_uses_only_exact_trust(self):
        # Hosted runners may inherit broad safe.directory entries. Isolate the
        # fixture from those entries so the negative check tests ownership.
        with patch.dict(os.environ, {
            'GIT_TEST_ASSUME_DIFFERENT_OWNER': '1',
            'GIT_CONFIG_GLOBAL': os.devnull,
            'GIT_CONFIG_NOSYSTEM': '1',
            'GIT_CONFIG_COUNT': '0',
        }):
            rejected = subprocess.run(
                ['git', '-C', str(self.source), 'cat-file', '-e', self.commit],
                capture_output=True,
            )
            self.assertNotEqual(rejected.returncode, 0)
            bootstrap.stage(self.source)
        for package in bootstrap.PACKAGE_DIRS:
            self.assertTrue((self.client / package / 'pubspec.yaml').is_file())

    def test_local_edits_block_preparation_before_other_packages_are_written(self):
        package = self.client / bootstrap.PACKAGE_DIRS[-1]
        package.mkdir(parents=True)
        (package / 'pubspec.yaml').write_text('name: local-work\n')
        with self.assertRaisesRegex(ValueError, 'differs from pin'):
            bootstrap.stage(self.source)
        self.assertFalse((self.client / bootstrap.PACKAGE_DIRS[0]).exists())
        self.assertEqual((package / 'pubspec.yaml').read_text(), 'name: local-work\n')

    def test_empty_cache_fetches_only_the_pinned_commit_and_reuses_it(self):
        actual_run = subprocess.run
        fetches = []

        def run(command, **kwargs):
            if 'fetch' in command:
                fetches.append(command)
                self.assertEqual(command[-2], 'https://github.com/openmuseai/smartDocument.git')
                self.assertEqual(command[-1], self.commit)
                command = [*command[:-2], str(self.source), self.commit]
            return actual_run(command, **kwargs)

        cached = self.cache / 'smartDocument'
        with patch.object(bootstrap.subprocess, 'run', side_effect=run):
            bootstrap.stage(cached, fetch=True)
            bootstrap.stage(cached, fetch=True)
        self.assertEqual(len(fetches), 1)
        for package in bootstrap.PACKAGE_DIRS:
            self.assertTrue((self.client / package / 'pubspec.yaml').is_file())


class ReleaseBoundaryTests(unittest.TestCase):
    def test_protect_release_refs(self):
        with tempfile.TemporaryDirectory() as root:
            for key in ('GITHUB_REF_NAME', 'GITHUB_HEAD_REF', 'GITHUB_BASE_REF'):
                for ref in ('codex/release/mobile-1.0.4', 'release/1.0.4-rc1', 'v1.0.4'):
                    with self.assertRaisesRegex(ValueError, 'Binary-only'):
                        bootstrap.protect_release_checkout(Path(root), {key: ref})
            bootstrap.protect_release_checkout(Path(root), {'GITHUB_REF_NAME': 'release/1.0.3'})


if __name__ == '__main__':
    unittest.main()
