import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muse_resource_center/muse_resource_center.dart';
import 'package:openmuse_remote_agent/openmuse_remote_agent.dart';

void main() {
  const type =
      'application/vnd.openxmlformats-officedocument.presentationml.presentation';
  final task = 'a' * 64, ref = 'b' * 64;
  final bytes = utf8.encode('synthetic Office payload');
  final digest = resourceDigest(bytes);
  final params = {
    'name': 'Spring Plan.pptx',
    'mediaType': type,
    'revision': digest,
    'resourceRef': ref,
  };
  test('names are hints and cannot change the type or escape the task', () {
    expect(
      TaskArtifact.parse(task, 'w', {
        ...params,
        'name': '../private.html',
      })!.name,
      'OpenMuse-bbbbbbbbbbbb.pptx',
    );
    expect(
      TaskArtifact.parse(task, 'w', {
        ...params,
        'resourceRef': '../another-task',
      }),
      isNull,
    );
    expect(
      TaskArtifact.parse(task, 'w', {...params, 'mediaType': 'text/html'}),
      isNull,
    );
  });
  for (final mode in [
    'ok',
    'wrong-digest',
    'stale',
    'forbidden',
    'ambiguous',
    'switch',
  ]) {
    test('task file download $mode', () async {
      var reads = 0;
      final mock = MockClient((request) async {
        expect(request.followRedirects, isFalse);
        if (request.url.path.endsWith('/tasks/$task')) {
          return http.Response(
            jsonEncode({
              'events': [
                {
                  'seq': 1,
                  'method': 'user.text',
                  'params': {'text': 'Slides'},
                },
                {'seq': 2, 'method': 'artifact.ready', 'params': params},
                if (mode == 'ambiguous')
                  {
                    'seq': 3,
                    'method': 'artifact.ready',
                    'params': {...params, 'resourceRef': 'c' * 64},
                  },
                {'seq': 4, 'method': 'session.idle', 'params': {}},
              ],
            }),
            200,
          );
        }
        expect(
          request.url.path,
          endsWith('/tasks/$task/resources/$ref/download'),
        );
        reads++;
        return http.Response.bytes(
          mode == 'wrong-digest' ? [0, 1] : bytes,
          mode == 'forbidden' ? 403 : 200,
          headers: {
            'content-type': 'application/octet-stream',
            'etag': '"${mode == 'stale' ? '0' * 64 : digest}"',
          },
        );
      });
      await http.runWithClient(() async {
        final agent = RemoteAgentController(
          endpoint: RemoteAgentEndpoint(
            Uri.parse('https://example.test'),
            ({bool forceRefresh = false}) async => 'qa',
          ),
        );
        addTearDown(agent.dispose);
        await agent.selectTask({'id': task, 'workspaceId': 'w'});
        final file = agent.artifactAt(2)!;
        expect(
          agent.artifactNamed(task, 'Spring%20Plan.pptx')?.ref,
          mode == 'ambiguous' ? isNull : equals(ref),
        );
        expect(agent.artifactNamed(task, '../Spring%20Plan.pptx'), isNull);
        expect(agent.artifactNamed('other', 'Spring%20Plan.pptx'), isNull);
        if (mode == 'switch') await agent.selectTask(null, workspace: 'w');
        if (mode == 'ok' || mode == 'ambiguous') {
          expect((await agent.downloadArtifact(file)).bytes, bytes);
        } else {
          await expectLater(agent.downloadArtifact(file), throwsA(anything));
        }
        expect(reads, mode == 'switch' ? 0 : 1);
      }, () => mock);
    });
  }
}
