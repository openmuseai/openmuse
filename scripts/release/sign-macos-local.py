#!/usr/bin/env python3
"""Prepare a separate normal Desktop candidate for local Keychain acceptance.

Requires a matching Developer ID profile and an existing private signing key.
Never signs the installed app in place. This is not a notarization/publish tool.
"""
import argparse
from datetime import datetime, timezone
import fnmatch
import hashlib
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile


def run(*args):
    result = subprocess.run([str(a) for a in args], capture_output=True, timeout=120)
    if result.returncode:
        raise ValueError(result.stderr.decode(errors='replace').strip())
    return result.stdout


def validate_profile(profile, bundle_id, team, certificate, now):
    app_id = f'{team}.{bundle_id}'
    entitlements = profile.get('Entitlements', {})
    if profile.get('Platform') != ['OSX'] or not profile.get('ProvisionsAllDevices'):
        raise ValueError('PROFILE_TYPE: a Developer ID profile is required, not App Store/development')
    if profile.get('TeamIdentifier') != [team] or entitlements.get('com.apple.application-identifier') != app_id:
        raise ValueError('PROFILE_IDENTITY: profile does not authorize this team and normal bundle')
    expiration = profile['ExpirationDate'].replace(tzinfo=timezone.utc)
    if expiration <= now:
        raise ValueError('PROFILE_EXPIRED')
    if entitlements.get('get-task-allow') or entitlements.get('com.apple.security.get-task-allow'):
        raise ValueError('PROFILE_DEBUG: expected normal release authorization')
    fingerprints = {hashlib.sha1(x).hexdigest().upper() for x in profile.get('DeveloperCertificates', [])}
    if certificate not in fingerprints:
        raise ValueError('PROFILE_CERTIFICATE: profile does not include the selected signing certificate')
    if not any(fnmatch.fnmatchcase(app_id, pattern) for pattern in entitlements.get('keychain-access-groups', [])):
        raise ValueError('PROFILE_KEYCHAIN: profile does not authorize the app private Keychain group')
    return app_id


def validate_claims(claims, app_id):
    if claims.get('keychain-access-groups') not in (None, [], [app_id]):
        raise ValueError('SHARED_KEYCHAIN: refusing to replace an existing shared group policy')
    if claims.get('com.apple.security.application-groups'):
        raise ValueError('APP_GROUPS: use the full distribution signer for apps with shared containers')
    return {**claims, 'com.apple.application-identifier': app_id,
            'com.apple.developer.team-identifier': app_id.split('.')[0],
            'keychain-access-groups': [app_id]}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--profile', required=True, type=Path)
    parser.add_argument('--identity', required=True, help='Existing Developer ID Application certificate name')
    parser.add_argument('--team-id', required=True)
    args = parser.parse_args()
    source, output, profile_path = args.app.resolve(), args.output.resolve(), args.profile.resolve()
    if output.exists() or source == output or source in output.parents:
        parser.error('Choose a new output directory outside the input app')
    info = plistlib.loads((source / 'Contents/Info.plist').read_bytes())
    if info.get('CFBundleIdentifier') != 'com.openmuseai.office' or info.get('OpenMuseDistributionChannel') == 'app-store':
        parser.error('Expected the normal direct Desktop bundle; use the Store signer for App Store builds')
    if not re.fullmatch(r'[A-Z0-9]{10}', args.team_id):
        parser.error('Invalid team identifier')
    identities = run('security', 'find-identity', '-v', '-p', 'codesigning').decode()
    entries = re.findall(r'([A-F0-9]{40}) "([^"]+)"', identities)
    matches = [(fingerprint, name) for fingerprint, name in entries if name == args.identity]
    if len(matches) != 1 or not args.identity.startswith('Developer ID Application:') or not args.identity.endswith(f'({args.team_id})'):
        parser.error('Expected one valid existing Developer ID identity for this team')
    certificate = matches[0][0]
    profile = plistlib.loads(run('security', 'cms', '-D', '-i', profile_path))
    app_id = validate_profile(profile, info['CFBundleIdentifier'], args.team_id,
                              certificate, datetime.now(timezone.utc))
    run('codesign', '--verify', '--deep', '--strict', source)
    claims = plistlib.loads(run('codesign', '-d', '--entitlements', ':-', source))
    claims = validate_claims(claims, app_id)
    # Validate everything before creating output. A failed sign can only affect
    # this separate candidate; the user's installed normal application survives.
    output.mkdir(parents=True, mode=0o700)
    app = output / 'OpenMuse.app'
    run('ditto', source, app)
    shutil.copyfile(profile_path, app / 'Contents/embedded.provisionprofile')
    with tempfile.TemporaryDirectory(prefix='openmuse-local-sign-') as temporary:
        path = Path(temporary) / 'entitlements.plist'
        path.write_bytes(plistlib.dumps(claims))
        run('codesign', '--force', '--sign', args.identity, '--timestamp=none',
            '--entitlements', path, app)
    run('codesign', '--verify', '--deep', '--strict', app)
    details = subprocess.run(['codesign', '-d', '--verbose=4', str(app)], check=True,
                             capture_output=True, text=True, timeout=30).stderr
    if f'TeamIdentifier={args.team_id}' not in details:
        raise ValueError('SIGNED_TEAM_MISMATCH')
    receipt = {'kind': 'local-desktop-keychain-candidate', 'bundleId': info['CFBundleIdentifier'],
               'build': info['CFBundleVersion'], 'teamId': args.team_id,
               'profileSha256': digest(profile_path), 'certificateSha1': certificate,
               'profileExpiration': profile['ExpirationDate'].isoformat() + 'Z',
               'sourceExecutableSha256': digest(source / 'Contents/MacOS/OpenMuse'),
               'signedExecutableSha256': digest(app / 'Contents/MacOS/OpenMuse'),
               'deepStrictSignatureVerified': True, 'osLaunchVerified': False,
               'timestamped': False, 'notarized': False, 'published': False}
    (output / 'local-signing-receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
    print(f'Local candidate prepared: {app}; OS launch and real login/restart acceptance still required.')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, subprocess.TimeoutExpired) as error:
        raise SystemExit(str(error))
