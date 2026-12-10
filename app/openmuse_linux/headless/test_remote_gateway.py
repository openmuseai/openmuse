"""End-to-end assertions against the local remote-agent acceptance harness."""
import argparse
import base64
import concurrent.futures
import io
import json
import urllib.error
import urllib.request
import zipfile

API = '/api/openmuse/remote-agent/v1'
RECIPIENT = 'Local E2E model fixture'


def verify(origin, accounts, office_fixture=False):
    def request(method, path, account=None, data=None, expect=200, extra=None):
        headers = {'Content-Type': 'application/json', **(extra or {})}
        if account:
            headers['Authorization'] = 'Bearer ' + accounts[account]['token']
        req = urllib.request.Request(origin + API + path, method=method, headers=headers,
                                     data=json.dumps(data).encode() if data is not None else None)
        try:
            response = urllib.request.urlopen(req, timeout=45)
        except urllib.error.HTTPError as error:
            response = error
        if path.endswith('/events?after=0') and response.status == 200 and expect == 200:
            return response
        with response:
            result = json.load(response)
            assert response.status == expect, (method, path, response.status, result)
            return result

    def start(account):
        directory = request('GET', '/workspaces', account)
        response = request('POST', '/leases', account,
                           {'workspaceId': accounts[account]['workspace'], 'recipient': directory['recipient'],
                            'managedQuote': directory['managedQuote']}, 201)
        assert set(response) == {'leaseRef', 'workspaceId', 'expiresAtMs'}
        return response['leaseRef']

    def prompt(account, lease, marker):
        request('POST', f'/leases/{lease}/prompt', account, {'text': 'tenant-' + account}, 202)
        events = []
        with request('GET', f'/leases/{lease}/events?after=0', account) as response:
            for line in response:
                if line.startswith(b'data: '):
                    event = json.loads(line[6:])
                    events.append(event)
                    if event.get('method') == 'assistant.text' and marker in event.get('params', {}).get('text', ''):
                        return event
        raise AssertionError(events)

    request('GET', '/workspaces', expect=401)
    request('GET', '/workspaces', 'a', expect=403, extra={'Origin': 'https://blocked.example.test'})
    for key in ('a', 'b'):
        workspace = request('GET', '/workspaces', key)
        assert [item['id'] for item in workspace['workspaces']] == [accounts[key]['workspace']]
    request('POST', '/leases', 'b', {'workspaceId': accounts['a']['workspace'],
                                     'recipient': RECIPIENT}, 404)
    request('POST', '/leases', 'a', {'workspaceId': accounts['a']['workspace'],
                                     'recipient': 'unknown'}, 409)
    leases = {}
    try:
        with concurrent.futures.ThreadPoolExecutor() as pool:
            for key, lease in zip(('a', 'b'), pool.map(start, ('a', 'b'))):
                leases[key] = lease
        assert leases['a'] != leases['b']
        assert start('a') == leases['a']
        for method, suffix, body in (('GET', '/events?after=0', None),
                                     ('POST', '/prompt', {'text': 'foreign'}), ('DELETE', '', None)):
            request(method, f'/leases/{leases["a"]}{suffix}', 'b', body, 404)
        event_a = prompt('a', leases['a'], 'REMOTE_AGENT_ALPHA_OK')
        event_b = prompt('b', leases['b'], 'REMOTE_AGENT_BETA_OK')
        assert 'BETA' not in str(event_a) and 'ALPHA' not in str(event_b)
        office_checks = []
        if office_fixture:
            with urllib.request.urlopen(origin + '/fixture/office-proof', timeout=10) as response:
                documents = json.load(response)
            assert {document['account'] for document in documents} == {'a', 'b'}
            for document in documents:
                assert document['revisionChanged'] and document['crossTenantReadStatus'] == 404
                marker = 'OFFICE_ALPHA_WRITTEN' if document['account'] == 'a' else 'OFFICE_BETA_WRITTEN'
                content = base64.b64decode(document['contentBase64'])
                with zipfile.ZipFile(io.BytesIO(content)) as archive:
                    document_xml = archive.read('word/document.xml')
                    assert marker.encode() in document_xml
                    assert b'OpenMuse tenant document' not in document_xml
                office_checks.append({'account': document['account'], 'verifiedParagraph': marker,
                                      'crossTenantReadStatus': document['crossTenantReadStatus']})
        request('DELETE', f'/leases/{leases["a"]}', 'a')
        request('GET', f'/leases/{leases["a"]}/events?after=0', 'a', expect=404)
        leases.pop('a')
        print(json.dumps({'status': 'passed', 'concurrentLeases': 2,
                          'crossTenant': ['workspace', 'prompt', 'events', 'release'],
                          'bash': ['ALPHA wrote a leased file', 'BETA could not see it'],
                          'office': office_checks,
                          'model': 'deterministic fixture',
                          'confirmedAssistantEvents': [event_a['method'], event_b['method']]}))
    finally:
        for key, lease in leases.items():
            request('DELETE', f'/leases/{lease}', key)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--origin', default='http://127.0.0.1:18751')
    parser.add_argument('--account-fixture', required=True)
    args = parser.parse_args()
    with open(args.account_fixture) as fixture:
        config = json.load(fixture)
        verify(args.origin, config['accounts'], bool(config.get('officeDocumentBase64')))
