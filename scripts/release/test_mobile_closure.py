#!/usr/bin/env python3
"""Regression tests for the mobile exclusion boundary."""
import gzip
import hashlib
import importlib.util
import io
import json
from unittest.mock import patch
from pathlib import Path, PurePosixPath, PureWindowsPath
import tempfile
import unittest
import zipfile

spec = importlib.util.spec_from_file_location('closure', Path(__file__).with_name('verify-mobile-closure.py'))
closure = importlib.util.module_from_spec(spec)
spec.loader.exec_module(closure)


class MobileClosureTests(unittest.TestCase):
    def test_build_paths_are_blocked_even_inside_a_pinned_library(self):
        home = ('Users', 'builder', 'src', 'a.dart')
        for value in (str(PurePosixPath('/', *home)).encode(),
                      str(PureWindowsPath('C:/', *home)).encode('utf-16le')):
            name = 'lib/example.so'
            profile = dict(pdfFiles={name: hashlib.sha256(value).hexdigest()}, bundledArtifacts={})
            self.assertIn(name + ': local build path', closure.inspect_payload(name, value, profile=profile))
        self.assertEqual(closure.inspect_payload('App', b'package:openmuse_generated/foo.dart'), [])

    def test_ipa_allows_only_empty_directory_entries_above_pinned_files(self):
        folder = 'Payload/Runner.app/Frameworks/pdf_rebuild_flutter/'
        name = folder + 'asset'
        profile = dict(pdfFiles={name: hashlib.sha256(b'pin').hexdigest()},
                       pdfMetadata=set(), bundledArtifacts={}, allowedHostIdentifiers=[])
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'test.ipa'
            for entry, body, valid in [(folder, b'', True), (folder, b'bad', False),
                                       (folder + 'extra/', b'', False),
                                       (folder + 'extra', b'', False)]:
                with self.subTest(entry=entry, body=body):
                    with zipfile.ZipFile(path, 'w') as archive:
                        archive.writestr(entry, body)
                        archive.writestr(name, b'pin')
                    if valid:
                        closure.verify(path, profile)
                    else:
                        with self.assertRaises(SystemExit):
                            closure.verify(path, profile)

    def test_pdf_sdk_allows_only_pinned_files_and_never_flutter_sources(self):
        name = 'Frameworks/libpdfium.dylib'
        data = b'pdfium'
        profile = dict(pdfFiles={name: hashlib.sha256(data).hexdigest()},
                       pdfMetadata={'lib/arm64-v8a/libapp.so'},
                       bundledArtifacts={}, allowedHostIdentifiers=[])
        self.assertFalse(closure.inspect_payload(name, data, profile=profile))
        self.assertTrue(closure.inspect_payload(name, data + b'x', profile=profile))
        self.assertTrue(closure.inspect_payload('other.so', data, profile=profile))
        for path in ['lib/foo.dart', 'app.dill', 'assets/kernel_blob.bin', 'lib/core.cpp']:
            self.assertTrue(closure.inspect_payload(path, b'x', profile=profile))
        for marker in [b'pdfium_flutter', b'word_core', b'cn_wps', b'genoffice']:
            self.assertTrue(closure.inspect_payload('lib/arm64-v8a/libapp.so', marker, profile=profile))

    def test_neutral_file_name_does_not_hide_implementation(self):
        self.assertTrue(closure.inspect_payload('libapp.so', b'package:openmuse_siyuan_client/view.dart'))
        self.assertTrue(closure.inspect_payload('classes.dex', 'GenOffice'.encode('utf-16le')))

    def test_flutter_notices_are_inspected_after_decompression(self):
        self.assertTrue(closure.inspect_payload('NOTICES.Z', gzip.compress(b'SiYuan upstream')))

    def test_nested_offline_plugin_is_inspected(self):
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, 'w', zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('editor/index.js', b'GenOffice')
        self.assertTrue(closure.inspect_payload('neutral.mcpb', buffer.getvalue()))

    def test_smart_document_and_required_other_notices_are_allowed(self):
        self.assertFalse(closure.inspect_payload('NOTICES.Z', gzip.compress(b'AppFlowy MPL-2.0; SmartDocument')))

    def test_resolved_dependency_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / 'package_config.json'
            config.write_text('{"packages":[{"name":"openmuse_siyuan_client"}]}')
            with self.assertRaises(SystemExit):
                closure.verify(config)

    def test_expansion_budget_fails_closed(self):
        with self.assertRaises(ValueError):
            closure.inspect_payload('NOTICES.Z', gzip.compress(b'a' * 10000), budget=[1000])


class Mobile103ClosureTests(unittest.TestCase):
    suffix = 'flutter_assets/assets/bundled/slides-0.9.7.mcpb'

    def bundle(self, content=b'GenOffice; Apache-2.0'):
        buffer = io.BytesIO()
        with zipfile.ZipFile(buffer, 'w', zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('web/index.html', content)
            archive.writestr('licenses/genoffice.txt', b'GenOffice Apache-2.0')
        return buffer.getvalue()

    def profile(self, data):
        value = closure.load_profile('mobile-1.0.3')
        value['bundledArtifacts'][self.suffix] = hashlib.sha256(data).hexdigest()
        return value

    def test_only_exact_pinned_artifact_permits_genoffice(self):
        data = self.bundle()
        profile = self.profile(data)
        name = 'assets/' + self.suffix
        self.assertFalse(closure.inspect_payload(name, data, profile=profile))
        self.assertTrue(closure.inspect_payload(name, data))
        self.assertTrue(closure.inspect_payload('renamed.mcpb', data, profile=profile))

    def test_digest_mismatch_fails_closed(self):
        data = self.bundle()
        bad = closure.inspect_payload(self.suffix, data + b'x', profile=self.profile(data))
        self.assertTrue(any('SHA-256 mismatch' in item for item in bad))

    def test_other_engines_are_still_rejected_in_a_pinned_bundle(self):
        for marker in [b'SiYuan', b'word_core', b'pdfrx', b'gridcraft']:
            data = self.bundle(b'GenOffice ' + marker)
            self.assertTrue(closure.inspect_payload(self.suffix, data, profile=self.profile(data)))

    def test_nested_compressed_implementation_is_still_inspected(self):
        inner = io.BytesIO()
        with zipfile.ZipFile(inner, 'w') as archive:
            archive.writestr('NOTICES.Z', gzip.compress(b'SiYuan'))
        data = self.bundle(inner.getvalue())
        self.assertTrue(closure.inspect_payload(self.suffix, data, profile=self.profile(data)))

    def test_host_identifier_is_exact_not_a_global_engine_waiver(self):
        profile = closure.load_profile('mobile-1.0.3')
        self.assertFalse(closure.inspect_payload('libapp.so', b'io.openmuse/genoffice-pptx', profile=profile))
        self.assertTrue(closure.inspect_payload('libapp.so', b'io.openmuse/genoffice-pptx GenOffice', profile=profile))
        self.assertTrue(closure.inspect_payload('libapp.so', b'@genoffice/engine', profile=profile))

    def test_ui_bridge_key_is_allowed_only_inside_the_exact_reviewed_artifact(self):
        data = self.bundle(b'GenOffice aiOfficeTabs')
        self.assertFalse(closure.inspect_payload(self.suffix, data, profile=self.profile(data)))
        self.assertTrue(closure.inspect_payload('libapp.so', b'aiOfficeTabs', profile=self.profile(data)))
        data = self.bundle(b'GenOffice ioffice other_api')
        self.assertTrue(closure.inspect_payload(self.suffix, data, profile=self.profile(data)))

    def test_profile_requires_the_reviewed_asset(self):
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaises(SystemExit):
                closure.verify(Path(directory), closure.load_profile('mobile-1.0.3'))

    def test_exact_bundle_in_an_app_is_accepted_without_dropping_notices(self):
        data = self.bundle()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            asset = root / 'Frameworks/App.framework' / self.suffix
            asset.parent.mkdir(parents=True)
            asset.write_bytes(data)
            closure.verify(root, self.profile(data))

    def test_utf16_host_identifiers_are_handled_without_allowing_others(self):
        profile = closure.load_profile('mobile-1.0.3')
        self.assertFalse(closure.inspect_payload('classes.dex', 'io.openmuse/genoffice-pptx'.encode('utf-16le'), profile=profile))
        self.assertTrue(closure.inspect_payload('classes.dex', 'SiYuan'.encode('utf-16le'), profile=profile))


class CompositionTests(unittest.TestCase):
    def test_combined_profile_is_exact(self):
        for platform, file, prefix in [('android', 'app.aab', 'base/assets/'),
                                       ('ios', 'app.ipa', 'Payload/Runner.app/Frameworks/App.framework/')]:
            with patch.object(closure, 'pdf_profile', return_value=dict(pdfFiles={'lib': 'test'}, pdfMetadata=set())):
                profile = closure.mobile104_profile(platform, Path(file))
            name, = profile['bundledArtifacts']
            self.assertEqual(name, prefix + 'flutter_assets/assets/bundled/slides-0.9.8.mcpb')
            self.assertFalse(closure.artifact_match('nested/' + name, name, profile))
            self.assertTrue(closure.inspect_payload(name, b'changed', profile=profile))
            self.assertTrue(closure.inspect_payload('elsewhere', b'pdfium', profile=profile))

    def test_pdf_packages_must_be_resolved_from_pinned_locations(self):
        with tempfile.TemporaryDirectory() as tmp, patch.dict('os.environ', {'PUB_CACHE': tmp}):
            root = Path(tmp).resolve()
            config = root / 'package_config.json'
            digest = root / 'hosted-hashes/pub.dev/pdfrx_engine-0.4.7.sha256'
            digest.parent.mkdir(parents=True)
            digest.write_text('4399846809a75aed03881d8b8a19e5e70addd4b46b22fd94a0effd8859258f07')
            packages = []
            for name, rel in [('pdf_rebuild_flutter', 'sdk'), ('pdfrx', 'sdk/third_party/pdfrx'),
                              ('pdfium_dart', 'sdk/third_party/pdfium_dart'),
                              ('pdfrx_engine', 'hosted/pub.dev/pdfrx_engine-0.4.7')]:
                (root / rel).mkdir(parents=True)
                packages.append(dict(name=name, rootUri=rel))
            profile = dict(sdkRoot=root / 'sdk')
            packages.append(dict(name='pdfium_flutter', rootUri='sdk'))
            config.write_text(json.dumps(dict(packages=packages)))
            self.assertEqual(closure.check_packages(config, profile), ['pdfium_flutter'])
            packages[1]['rootUri'] = 'other'
            config.write_text(json.dumps(dict(packages=packages)))
            with self.assertRaisesRegex(ValueError, 'Unverified PDF package'):
                closure.check_packages(config, profile)


    def test_code_resources_only_allows_verified_file_names(self):
        profile = {'pdfFiles': {'Frameworks/libpdfium.dylib': 'pin'}, 'allowedHostIdentifiers': []}
        files = {'Frameworks/libpdfium.dylib': b'hash'}
        def check():
            data = closure.plistlib.dumps(dict(files2=files))
            return closure.resource_identifiers(data, profile, '')
        self.assertFalse(check())
        files['Frameworks/libpdfium.dylib'] = 'word_editor'
        self.assertIn('word_editor', check())
        files['other/pdfium'] = b'hash'
        self.assertIn('pdfium', check())

    def test_wrong_sdk_digest_stops_before_signature_comparison(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / 'libpdfium.dylib'
            source.write_bytes(b'changed')
            with patch.object(closure.subprocess, 'run') as command:
                self.assertFalse(closure.matches_signed_sdk(b'payload', source, 'wrong'))
                command.assert_not_called()


if __name__ == '__main__':
    unittest.main()


class RegistrantTests(unittest.TestCase):
    def test_android_registration_required_in_dex_not_resources(self):
        for prefix in ['', 'base/dex/']:
            with zipfile.ZipFile(io.BytesIO(), 'w') as apk:
                marker = b'Lio/flutter/plugins/GeneratedPluginRegistrant;'
                apk.writestr('assets/description', marker)
                apk.writestr(prefix + 'classes.dex', b'Lcom/github/dart_lang/jni/JniPlugin;')
                with self.assertRaisesRegex(SystemExit, 'GeneratedPluginRegistrant'):
                    closure.require_android_registrant(apk)
                apk.writestr(prefix + 'classes2.dex', marker)
                closure.require_android_registrant(apk)
