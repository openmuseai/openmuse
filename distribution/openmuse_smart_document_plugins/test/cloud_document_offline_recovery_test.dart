import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmuse_mobile_cloud/openmuse_mobile_cloud.dart';
import 'package:openmuse_smart_document/openmuse_smart_document.dart';
import 'package:openmuse_plugin_sdk/openmuse_plugin_sdk.dart';
import 'package:openmuse_resource_center/openmuse_resource_center.dart';
import 'package:openmuse_smart_document_plugin/openmuse_smart_document_plugin.dart';
import 'package:openmuse_smart_document_plugins/openmuse_smart_document_plugins.dart';
import 'package:openmuse_smart_document_plugins/src/cloud_document_read_projection.dart';

class Auth extends ChangeNotifier implements OpenMuseAuthenticationController {
  Auth(this.subject);
  String subject;
  @override
  OpenMuseAuthenticationSnapshot get snapshot => OpenMuseAuthenticationSnapshot(
    phase: OpenMuseAuthenticationPhase.authenticated,
    identity: OpenMuseAuthenticatedIdentity(
      subject: subject,
      email: '$subject@fixture.invalid',
    ),
  );
  @override
  Future<String?> accessToken({bool forceRefresh = false}) async =>
      'local-fixture-only';
  @override
  Future<void> restore() async {}
  @override
  Future<void> signInWithPassword(String email, String password) async {}
  @override
  Future<void> signOut() async {
    subject = 'signed-out-local';
    notifyListeners();
  }
}

const workspaceId = '5e554bd2-4b6b-4f55-a4cf-8a9cb47c1cbb';
const documentId = 'a5f6987b-11ba-4596-90fd-9a0c885a4022';

void main() {
  late HttpServer server;
  late Directory directory;
  late Uri origin;
  late Auth auth;
  late AppFlowyCloudWorkspaceService service;
  late AppFlowyDocumentWorkspace composition;
  late ResourceCenterHub hub;
  late ResourceCenterController center;
  late OpenMusePluginRegistry registry;
  var status = 503;
  var contentStatus = 200;
  var requests = 0;
  var originalLiveRoutes = false;
  List<int> originalState = [];
  Completer<void>? contentStarted, contentRelease;

  void bind(String account) {
    auth = Auth(account);
    hub = ResourceCenterHub(scope: account);
    registry = OpenMusePluginRegistry(
      context: OpenMusePluginContext(executeHostCommand: (_, _) async => null),
    );
    center = ResourceCenterController(hub: hub, registry: registry);
    composition = AppFlowyDocumentWorkspace(
      authentication: auth,
      service: service,
      checkpointRoot: directory,
    )..attach(center);
  }

  Future<void> unbind() async {
    composition.dispose();
    center.dispose();
    registry.dispose();
    auth.dispose();
    await hub.dispose();
  }

  CloudDocumentProjectionKey key(String account) => CloudDocumentProjectionKey(
    account: account,
    origin: origin,
    workspace: workspaceId,
    document: documentId,
  );
  CloudDocumentReadProjectionCache cache() => CloudDocumentReadProjectionCache(
    read: (key) => createSmartDocumentStore(
      'cloud-document-read-projections',
      key,
      nativeRoot: directory.path,
    ).read(),
    write: (key, value) => createSmartDocumentStore(
      'cloud-document-read-projections',
      key,
      nativeRoot: directory.path,
    ).write(value),
    remove: (key) async {
      final store =
          createSmartDocumentStore(
                'cloud-document-read-projections',
                key,
                nativeRoot: directory.path,
              )
              as RemovableDocumentStore;
      await store.remove();
    },
  );
  ResourceReference reference() => ResourceReference(
    identity: ResourceIdentity(
      scope: hub.scope,
      source: composition.sourceId,
      workspace: workspaceId,
      mount: 'pages',
      resource: documentId,
    ),
  );
  Future<void> seed({String objectId = documentId}) async {
    final c = cache();
    final k = key('alice');
    await c.remember(
      k,
      CloudDocumentReadProjection(
        name: '已读取的本机文档',
        ancestors: [],
        seed: OpenMuseSmartDocumentPlugin.encodeSnapshot({
          'objectId': objectId,
          'docState': base64Encode([1, 2, 3]),
        }),
      ),
      readEpoch: await c.beginRead(k),
      isCurrent: () => true,
    );
  }

  setUp(() async {
    status = 503;
    contentStatus = 200;
    requests = 0;
    originalLiveRoutes = false;
    contentStarted = contentRelease = null;
    directory = await Directory.systemTemp.createTemp(
      'cloud-projection-admission22-',
    );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      requests++;
      expect(request.method, 'GET');
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      if (originalLiveRoutes && status == 200) {
        Object? data;
        if (request.uri.path == '/api/workspace') {
          data = [
            {
              'workspace_id': workspaceId,
              'workspace_name': 'Fixture workspace',
              'role': 'Owner',
            },
          ];
        } else if (request.uri.path.endsWith('/folder')) {
          data = {
            'view_id': workspaceId,
            'children': [
              {
                'view_id': documentId,
                'name': 'Live original document',
                'layout': 0,
                'children': [],
              },
            ],
          };
        } else if (request.uri.path.endsWith('/database')) {
          data = [];
        } else if (request.uri.path ==
            '/api/workspace/v1/$workspaceId/collab/$documentId') {
          contentStarted?.complete();
          if (contentRelease != null) await contentRelease!.future;
          if (contentStatus != 200) {
            request.response.statusCode = contentStatus;
            request.response.write('{}');
            await request.response.close();
            return;
          }
          data = {'doc_state': originalState};
        } else {
          throw StateError('Unexpected original route: ${request.uri.path}');
        }
        request.response.write(jsonEncode({'code': 0, 'data': data}));
      } else {
        request.response.write(
          status == 200 ? '{"code":0,"data":{"invalid":"catalog"}}' : '{}',
        );
      }
      await request.response.close();
    });
    service = AppFlowyCloudWorkspaceService(
      baseUri: origin,
      accessToken: () async => 'local-fixture-only',
      deviceId: 'projection-contract22',
      allowHttpForTesting: true,
    );
    bind('alice');
  });
  tearDown(() async {
    await unbind();
    service.closeClient();
    await server.close(force: true);
    await directory.delete(recursive: true);
  });

  test(
    'transient original catalog failure reopens same live identity read-only; other account cannot use bytes',
    () async {
      await seed();
      final opened = await hub.resolve(
        reference(),
        hub.access('offline-contract22', allowOfflineReplica: true),
      );
      expect(opened.content.record.readOnly, true);
      expect(opened.fromSnapshot, false);
      expect(opened.sourceOffline, isTrue);
      expect(opened.reference.identity, reference().identity);
      expect(
        OpenMuseSmartDocumentPlugin.decode(opened.content.bytes)['objectId'],
        documentId,
      );
      expect(composition.providerFor(opened.content.record), isNotNull);
      expect(requests, 1);
      await expectLater(
        hub.resolve(reference(), hub.access('strict-original-source23')),
        throwsA(isA<Exception>()),
      );
      await unbind();
      bind('bob');
      await expectLater(
        hub.resolve(
          reference(),
          hub.access('offline-contract22', allowOfflineReplica: true),
        ),
        throwsA(isA<Exception>()),
      );
      expect(await cache().load(key('bob'), isCurrent: () => true), isNull);
    },
  );
  test(
    'original read denial persists tombstone across provider restart; subsequent network failure cannot fall back',
    () async {
      await seed();
      status = 403;
      await expectLater(
        hub.resolve(
          reference(),
          hub.access('offline-contract22', allowOfflineReplica: true),
        ),
        throwsA(isA<ResourceFailure>().having((e) => e.code, 'code', 'DENIED')),
      );
      expect(await cache().load(key('alice'), isCurrent: () => true), isNull);
      await unbind();
      bind('alice');
      status = 503;
      await expectLater(
        hub.resolve(
          reference(),
          hub.access('offline-contract22', allowOfflineReplica: true),
        ),
        throwsA(isA<Exception>()),
      );
      expect(await cache().load(key('alice'), isCurrent: () => true), isNull);
    },
  );
  test(
    'malformed successful catalog cannot fall back and mismatched original object seed is rejected',
    () async {
      await seed();
      status = 200;
      await expectLater(
        hub.resolve(
          reference(),
          hub.access('offline-contract22', allowOfflineReplica: true),
        ),
        throwsA(isA<Exception>()),
      );
      status = 503;
      await seed(objectId: workspaceId);
      await expectLater(
        hub.resolve(
          reference(),
          hub.access('offline-contract22', allowOfflineReplica: true),
        ),
        throwsA(
          isA<ResourceFailure>().having(
            (e) => e.code,
            'code',
            'RESOURCE_MISMATCH',
          ),
        ),
      );
    },
  );
  Future<void> liveOriginalDocument() async {
    final core = await loadDocumentCore();
    final state = core.call({'action': 'open', 'objectId': documentId});
    try {
      originalState = base64Decode(state['docState'] as String);
    } finally {
      core.call({'action': 'close', 'handle': state['handle']});
    }
    originalLiveRoutes = true;
    status = 200;
  }

  test(
    'original body read denial after successful catalog becomes resource denial and retires recovery',
    () async {
      await liveOriginalDocument();
      await hub.resolve(reference(), hub.access('prime-before-body-denial23'));
      expect(
        await cache().load(key('alice'), isCurrent: () => true),
        isNotNull,
      );
      contentStatus = 403;
      await expectLater(
        hub.resolve(reference(), hub.access('strict-body-denial23')),
        throwsA(isA<ResourceFailure>().having((e) => e.code, 'code', 'DENIED')),
      );
      expect(await cache().load(key('alice'), isCurrent: () => true), isNull);
      status = 503;
      await expectLater(
        hub.resolve(
          reference(),
          hub.access('offline-after-body-denial23', allowOfflineReplica: true),
        ),
        throwsA(isA<Exception>()),
      );
    },
  );

  test(
    'successful original Folder and Document0 read creates durable projection used by later provider',
    () async {
      await liveOriginalDocument();
      final first = await hub.resolve(
        reference(),
        hub.access('online-prime22'),
      );
      expect(first.content.record.readOnly, false);
      final retained = await cache().load(key('alice'), isCurrent: () => true);
      expect(retained?.name, 'Live original document');
      expect(retained?.seed, first.content.bytes);
      await unbind();
      bind('alice');
      status = 503;
      final recovered = await hub.resolve(
        reference(),
        hub.access('cold-recovery22', allowOfflineReplica: true),
      );
      expect(recovered.content.record.readOnly, true);
      expect(recovered.fromSnapshot, false);
      expect(recovered.content.bytes, first.content.bytes);
    },
  );

  test(
    'late successful original content cannot revive a newer original read denial',
    () async {
      await liveOriginalDocument();
      contentStarted = Completer<void>();
      contentRelease = Completer<void>();
      final first = hub.resolve(reference(), hub.access('late-original22'));
      // Install the error expectation before releasing an in-flight response.
      final firstDenied = expectLater(
        first,
        throwsA(isA<ResourceFailure>().having((e) => e.code, 'code', 'DENIED')),
      );
      await contentStarted!.future;
      status = 403;
      await expectLater(
        hub.resolve(reference(), hub.access('new-denial22')),
        throwsA(isA<ResourceFailure>().having((e) => e.code, 'code', 'DENIED')),
      );
      contentRelease!.complete();
      await firstDenied;
      expect(await cache().load(key('alice'), isCurrent: () => true), isNull);
      await unbind();
      bind('alice');
      status = 503;
      await expectLater(
        hub.resolve(
          reference(),
          hub.access('after-denial-restart22', allowOfflineReplica: true),
        ),
        throwsA(isA<Exception>()),
      );
    },
  );
  test(
    'identity-only product open enters the original provider and preserves readonly recovery plus denial invalidation',
    () async {
      final modes = <({bool readOnly, bool allowEditing})>[];
      Future<void> installPresentation() async {
        registry.install(
          OpenMuseSmartDocumentPlugin(core: await loadDocumentCore()),
        );
        for (final descriptor in registry.descriptors.toList()) {
          await registry.activate(descriptor.id);
        }
        center.presentEditor = (presentation) async {
          modes.add((
            readOnly: presentation.session.record.readOnly,
            allowEditing: presentation.session.allowEditing,
          ));
        };
      }

      await liveOriginalDocument();
      await installPresentation();
      await composition.openDocumentReference(workspaceId, documentId);
      await Future<void>.delayed(Duration.zero);
      expect(modes, [(readOnly: false, allowEditing: true)]);
      await unbind();
      bind('alice');
      await installPresentation();
      status = 503;
      await composition.openDocumentReference(workspaceId, documentId);
      await Future<void>.delayed(Duration.zero);
      expect(modes, [
        (readOnly: false, allowEditing: true),
        (readOnly: true, allowEditing: false),
      ]);
      status = 403;
      await expectLater(
        composition.openDocumentReference(workspaceId, documentId),
        throwsA(isA<ResourceFailure>().having((e) => e.code, 'code', 'DENIED')),
      );
      expect(await cache().load(key('alice'), isCurrent: () => true), isNull);
      status = 503;
      await expectLater(
        composition.openDocumentReference(workspaceId, documentId),
        throwsA(isA<Exception>()),
      );
      expect(modes, hasLength(2));
    },
  );
  test(
    'original controller write-only downgrade retains read projection; read revocation invalidates it',
    () async {
      await liveOriginalDocument();
      final opened = await hub.resolve(
        reference(),
        hub.access('controller-observer22'),
      );
      final snapshot = OpenMuseSmartDocumentPlugin.decode(opened.content.bytes);
      final controller = await SmartDocumentController.open(
        core: await loadDocumentCore(),
        store: createSmartDocumentStore(
          'projection-observer-contract22',
          'controller',
          nativeRoot: directory.path,
        ),
        objectId: documentId,
        initialDocState: snapshot['docState'] as String,
        editable: false,
        syncInterval: null,
      );
      final session = ResourceEditorSession(
        opened: opened,
        allowEditing: false,
        lifetime: center.editorLifetime,
        commitContent: (_, _, _) async =>
            throw const ResourceFailure('READ_ONLY'),
        onOpened: (_) {},
        onChanged: (_) {},
      );
      final release = composition.observeDocumentContent(session, controller);
      try {
        controller.acceptRealtimeAccess(
          canRead: true,
          canWrite: false,
          reason: 'FORBIDDEN',
        );
        expect(
          await cache().load(key('alice'), isCurrent: () => true),
          isNotNull,
        );
        controller.acceptRealtimeAccess(
          canRead: false,
          canWrite: false,
          reason: 'FORBIDDEN',
        );
        final originalRequests = requests;
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        var retained = await cache().load(key('alice'), isCurrent: () => true);
        while (retained != null && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          retained = await cache().load(key('alice'), isCurrent: () => true);
        }
        expect(retained, isNull);
        expect(
          requests,
          originalRequests,
        ); // Only the original controller notification invalidates.
        await unbind();
        bind('alice');
        status = 503;
        await expectLater(
          hub.resolve(
            reference(),
            hub.access('controller-denial-cold22', allowOfflineReplica: true),
          ),
          throwsA(isA<Exception>()),
        );
      } finally {
        release?.call();
        await controller.close();
        session.dispose();
      }
    },
  );
}
