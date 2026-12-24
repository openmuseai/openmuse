import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import prepare_ios_frameworks as ios


class StagingTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.app = self.root / 'Runner.app'
        self.flutter = self.app / 'Frameworks/Flutter.framework'
        self.headers = self.flutter / 'Headers'
        self.headers.mkdir(parents=True)
        (self.flutter / 'Modules').mkdir()
        (self.flutter / 'PrivacyInfo.xcprivacy').touch()
        (self.flutter / 'Flutter').touch()
        (self.app / 'Runner').touch()
        self.env = dict(PLATFORM_NAME='iphoneos', CONFIGURATION='Release',
                        FLUTTER_BUILD_NAME='1.0.4', TARGET_BUILD_DIR=str(self.root),
                        EXECUTABLE_NAME='Runner', WRAPPER_NAME='Runner.app',
                        EXPANDED_CODE_SIGN_IDENTITY='test')

    def test_release_framework_metadata_only(self):
        with patch.object(ios, 'remove_debug_records', return_value=False), \
                patch.object(ios.subprocess, 'run') as sign:
            ios.prepare(self.env)
            self.assertEqual(sign.call_count, 2)
            self.assertEqual(sign.call_args_list[0].args[0][-1], self.flutter)
        self.assertFalse(self.headers.exists())
        self.assertFalse((self.flutter / 'Modules').exists())
        self.assertTrue((self.flutter / 'PrivacyInfo.xcprivacy').exists())

    def test_douyin_data_bundle(self):
        bundle = self.app / 'DYOpenCore.bundle'
        bundle.mkdir()
        path = bundle / 'Info.plist'
        info = {'CFBundleIdentifier': 'org.cocoapods.DYOpenCore',
                'CFBundlePackageType': 'BNDL', 'CFBundleExecutable': 'DYOpenCore'}
        path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        executable = bundle / 'DYOpenCore'
        executable.touch()
        ios.prepare_douyin_resources(self.app)
        self.assertEqual(plistlib.loads(path.read_bytes()), info)
        executable.unlink()
        ios.prepare_douyin_resources(self.app)
        ios.prepare_douyin_resources(self.app)
        del info['CFBundleExecutable']
        self.assertEqual(plistlib.loads(path.read_bytes()), info)

    def test_speech_binary_minimum_matches_info_and_respects_app_target(self):
        framework = self.app / 'Frameworks/SherpaOnnxC.framework'
        framework.mkdir()
        path = framework / 'Info.plist'
        path.write_bytes(plistlib.dumps({'MinimumOSVersion': '13.0'}))
        with patch.object(ios.subprocess, 'check_output', return_value='    minos 15.1'):
            with self.assertRaises(ValueError):
                ios.align_sherpa_minimum(framework, '14.0')
            self.assertTrue(ios.align_sherpa_minimum(framework, '15.1'))
            self.assertEqual(plistlib.loads(path.read_bytes())['MinimumOSVersion'], '15.1')
            self.assertFalse(ios.align_sherpa_minimum(framework, '15.1'))

    def test_pdf_frameworks_are_embedded_and_signed(self):
        import ios_pdf
        libs = self.app / 'Frameworks'
        for lib in ios_pdf.LIBS:
            (libs / lib).write_bytes(b'pdf')
        (self.root / '.dart_tool').mkdir()
        (self.root / '.dart_tool/package_config.json').write_text('/ios-pdf/')
        with patch.object(ios_pdf, 'rebase') as rebase, \
                patch.object(ios, 'remove_debug_records', return_value=False), \
                patch.object(ios.subprocess, 'run') as sign:
            ios.prepare({**self.env, 'SDK_NAME': 'iphoneos', 'SRCROOT': str(self.root / 'ios')})
        self.assertEqual(rebase.call_count, 2)
        self.assertEqual(sign.call_count, 6)
        for lib, name in ios_pdf.LIBS.items():
            image = libs / ios_pdf.relative(lib)
            self.assertEqual(image.read_bytes(), b'pdf')
            self.assertFalse((libs / lib).exists())
            meta = plistlib.loads((image.parent / 'Info.plist').read_bytes())
            self.assertEqual(meta['CFBundleExecutable'], name)

    def test_not_a_release_device(self):
        for overrides in [dict(PLATFORM_NAME='iphonesimulator'), dict(CONFIGURATION='Debug'),
                          dict(FLUTTER_BUILD_NAME='1.0.3')]:
            ios.prepare({**self.env, **overrides})
        self.assertTrue(self.headers.exists())

    def test_symlink_and_absent_signer(self):
        with self.assertRaises(ValueError):
            ios.prepare({**self.env, 'EXPANDED_CODE_SIGN_IDENTITY': ''})
        self.headers.rmdir()
        self.headers.symlink_to(self.root)
        with self.assertRaises(ValueError):
            ios.prepare(self.env)
        self.assertTrue((self.app / 'Runner').exists())

    def test_ffi_exports_must_match(self):
        with patch.object(ios.subprocess, 'check_output', return_value=b' OSO '), \
                patch.object(ios, 'symbols', side_effect=[[b'one'], []]), \
                patch.object(ios.subprocess, 'run'), self.assertRaises(ValueError):
            ios.remove_debug_records(self.app / 'Runner')
