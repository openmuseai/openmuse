#!/usr/bin/env python3
"""Verify the checked-in canonical DSH frontend against its pinned inputs."""
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parents[2]
assets = root / 'packages/openmuse_remote_agent_frontend/assets'
manifest = json.loads((assets / 'provenance.json').read_text())

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

if manifest.get('schema') != 'openmuse.dsh-frontend/1':
    raise SystemExit('Unsupported DSH frontend provenance')
if digest(root / 'third_party/dsh/package-lock.json') != manifest['lockSha256']:
    raise SystemExit('DSH lock changed: regenerate the shared frontend')
for name, expected in manifest['sourceInputs'].items():
    if digest(root / name) != expected:
        raise SystemExit(f'DSH source changed: regenerate the shared frontend ({name})')
for name, expected in manifest['artifacts'].items():
    if Path(name).name != name or digest(assets / name) != expected:
        raise SystemExit(f'DSH frontend artifact mismatch: {name}')
print('Verified canonical DSH frontend, pinned inputs, assets and license notices')
