"""Exercise the sandbox CLI against the shared service without an external model."""
import base64
import hashlib
import io
import json
import os
import subprocess
import unittest
import zipfile

from .support import Fixture, HEADLESS


class PresentationDelivery(unittest.TestCase):
    def test_upload_is_bound_to_the_workspace_and_exact_bytes(self):
        service = Fixture()
        self.addCleanup(service.close)
        lease = service.api('POST', '/v1/leases', {'workspaceId': 'work', 'ttlMs': 30000})
        env = {
            'PATH': os.environ['PATH'],
            'AGENT_WORKSPACE': str(service.directory),
            'OPENMUSE_ENDPOINT': service.endpoint,
            'OPENMUSE_WORKSPACE_ID': 'work',
            'OPENMUSE_CAPABILITY': lease['capability'],
        }
        pages = [{'title': 'Spring'}, {'title': 'Lunch', 'body': 'Picnic'}]
        result = subprocess.run(
            ['node', str(HEADLESS / 'openmuse.mjs'), 'slides', 'Spring.pptx', json.dumps(pages)],
            check=True, env=env, capture_output=True, timeout=20,
        )
        receipt = json.loads(result.stdout)
        uri = '/v1/resources/' + receipt['resourceRef']
        service.api('GET', uri, principal='b', expected=404)
        service.api('POST', '/v1/leases/' + lease['leaseRef'] + '/release', {})
        service.api('GET', uri, principal=lease['capability'], expected=401)
        data = service.api('GET', uri)
        binary = base64.b64decode(data['contentBase64'], validate=True)
        self.assertEqual(binary, (service.directory / 'Spring.pptx').read_bytes())
        self.assertEqual(hashlib.sha256(binary).hexdigest(), receipt['revision'])
        self.assertEqual(data['resource']['revision'], receipt['revision'])
        with zipfile.ZipFile(io.BytesIO(binary)) as deck:
            self.assertIsNone(deck.testzip())
            self.assertIn(b'Spring', deck.read('ppt/slides/slide1.xml'))
            self.assertIn(b'Picnic', deck.read('ppt/slides/slide2.xml'))
