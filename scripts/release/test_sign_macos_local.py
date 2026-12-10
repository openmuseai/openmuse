import copy
from datetime import datetime, timedelta, timezone
import hashlib
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location('local_signer', Path(__file__).with_name('sign-macos-local.py'))
signer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signer)


class LocalSigningPolicyTest(unittest.TestCase):
    def setUp(self):
        self.now = datetime.now(timezone.utc)
        self.cert = b'public-test-certificate'
        self.fingerprint = hashlib.sha1(self.cert).hexdigest().upper()
        self.profile = {'Platform': ['OSX'], 'ProvisionsAllDevices': True,
                        'TeamIdentifier': ['ABCDEFGHIJ'], 'DeveloperCertificates': [self.cert],
                        'ExpirationDate': self.now + timedelta(days=1),
                        'Entitlements': {'com.apple.application-identifier': 'ABCDEFGHIJ.com.openmuseai.office',
                                         'keychain-access-groups': ['ABCDEFGHIJ.*']}}

    def validate(self, profile):
        return signer.validate_profile(profile, 'com.openmuseai.office', 'ABCDEFGHIJ', self.fingerprint, self.now)

    def test_rejects_store_development_expired_and_foreign_signing_authority(self):
        for field, value, expected in [('ProvisionsAllDevices', False, 'PROFILE_TYPE'),
                                       ('Platform', ['iOS'], 'PROFILE_TYPE'),
                                       ('ExpirationDate', self.now, 'PROFILE_EXPIRED'),
                                       ('TeamIdentifier', ['OTHERTEAM0'], 'PROFILE_IDENTITY'),
                                       ('DeveloperCertificates', [b'another-cert'], 'PROFILE_CERTIFICATE')]:
            with self.subTest(field=field):
                profile = copy.deepcopy(self.profile)
                profile[field] = value
                with self.assertRaisesRegex(ValueError, expected):
                    self.validate(profile)

    def test_requires_private_keychain_authorization_and_release_profile(self):
        profile = copy.deepcopy(self.profile)
        profile['Entitlements']['keychain-access-groups'] = ['ABCDEFGHIJ.some-other-app']
        with self.assertRaisesRegex(ValueError, 'PROFILE_KEYCHAIN'):
            self.validate(profile)
        profile = copy.deepcopy(self.profile)
        profile['Entitlements']['get-task-allow'] = True
        with self.assertRaisesRegex(ValueError, 'PROFILE_DEBUG'):
            self.validate(profile)

    def test_claims_only_app_private_group_and_preserves_runtime_settings(self):
        app_id = self.validate(self.profile)
        claims = {'com.apple.security.app-sandbox': False, 'com.apple.security.network.client': True}
        result = signer.validate_claims(claims, app_id)
        self.assertTrue(result['com.apple.security.network.client'])
        self.assertFalse(result['com.apple.security.app-sandbox'])
        self.assertEqual(result['keychain-access-groups'], [app_id])
        for protected in [{'keychain-access-groups': ['ABCDEFGHIJ.shared']},
                          {'com.apple.security.application-groups': ['ABCDEFGHIJ.shared']}]:
            with self.assertRaises(ValueError):
                signer.validate_claims(protected, app_id)


if __name__ == '__main__':
    unittest.main()
