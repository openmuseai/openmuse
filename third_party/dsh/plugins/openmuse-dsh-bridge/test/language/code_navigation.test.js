import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, readFile, stat, realpath, rm, mkdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve, relative, isAbsolute } from 'node:path';
import { resolveSessionFiles, readSessionFile } from '../../lib/resource_files.js';
import { codeNavigation, manageNavigationPlugins } from '../../lib/code_navigation.js';

test('real Dart owner adapter: opt-in, cross-file function/method, version fence, release', async t => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'navigation-owner-')));
  const policy = join(root, 'config'); await mkdir(policy);
  const dart = process.env.OPENMUSE_TEST_DART;
  assert.ok(dart, 'Set OPENMUSE_TEST_DART to the installed Dart executable for this real language test.');
  await writeFile(join(policy, 'profiles.json'), JSON.stringify({ dart: { command: dart, args: ['language-server', '--protocol=lsp'], extensions: ['.dart'], languageId: 'dart', initializationOptions: { onlyAnalyzeProjectsWithOpenFiles: true } } }));
  await writeFile(join(root, '定义.dart'), 'String greeting() => "FUNCTION_OK";\nclass Service {\n  String greet() => "METHOD_OK";\n}\n');
  await writeFile(join(root, 'main.dart'), "import '定义.dart';\nvoid main() {\n  print(greeting());\n  print(Service().greet());\n}\n");
  const cleanups = [];
  const services = {
    codeNavigationConfig: { directory: policy, artifactsRoot: new URL('../../../../navigation-artifacts/', import.meta.url).pathname },
    fs: { resolve: async (p, options = {}) => realpath(resolve(options.cwd ?? root, p)), processPath: x => x, contains: (a, b) => { const r = relative(a, b); return !r || !r.startsWith('..') && !isAbsolute(r); } },
    sessionPersistence: { stat: async () => ({ header: { cwd: root } }) },
    workspaceFiles: {
      stat: async (scope, p) => { const absolutePath = await realpath(resolve(scope.workspaceRoot, p)); return { absolutePath, bytes: (await stat(absolutePath)).size }; },
      readBytes: async (scope, p) => ({ absolutePath: await realpath(resolve(scope.workspaceRoot, p)), data: await readFile(resolve(scope.workspaceRoot, p)), eof: true }),
    },
  };
  const ctx = { get: key => services[key], effect: f => cleanups.push(f()) };
  t.after(async () => { for (const dispose of cleanups) await dispose(); await rm(root, { recursive: true, force: true }); });
  const partition = 'account:test';
  const serviceId = 'com.openmuse.code-navigation', dartId = serviceId + '.dart';
  const manage = (operation, pluginId, options = {}) => manageNavigationPlugins(ctx, { partition, operation, pluginId, options });
  await manage('install', serviceId);
  await manage('enable', serviceId);
  await manage('install', dartId);
  let config = await manage('plan', dartId);
  await manage('configure', dartId, { expectedRevision: config.revision, values: { sdkPath: dart } });
  await manage('detect', dartId);
  await manage('enable', dartId);
  const resolved = await resolveSessionFiles(ctx, { locator: { kind: 'canonical', target: 'main.dart', context: { sessionId: 'test-session' } } });
  const ref = resolved.matches[0].ref;
  const content = await readSessionFile(ctx, { ref });
  const request = { ref, partition: 'account:test', generation: 1 };
  const call = (operation, extra = {}) => codeNavigation(ctx, { ...request, operation, ...extra });
  assert.equal((await call('status')).enabled, false);
  assert.equal((await call('status')).instances, 0);
  await assert.rejects(call('definition', { digest: content.digest, line: 2, character: 10 }), /DISABLED/);
  assert.equal((await call('enable')).enabled, true);
  assert.equal((await call('status')).instances, 0);
  const definition = await call('definition', { digest: content.digest, line: 2, character: 10 });
  assert.equal(definition.matches[0].label, '定义.dart');
  assert.equal(definition.matches[0].selectionRange.start.line, 0);
  // A real mounted workspace query must work with the same manager/runtime as
  // session links, regardless of which source performed the first query.
  const mounted = await codeNavigation(ctx, { ...request, root, path: join(root, 'main.dart'), operation: 'definition', digest: content.digest, line: 2, character: 10 }, undefined, true);
  assert.equal(mounted.matches[0].label, '定义.dart');
  assert.ok(!JSON.stringify(mounted).includes(root));
  await assert.rejects(codeNavigation(ctx, { ...request, root: join(root, 'config'), path: join(root, 'main.dart'), operation: 'status' }, undefined, true), /DENIED/);
  const method = await call('definition', { digest: content.digest, line: 3, character: 19 });
  assert.equal(method.matches[0].label, '定义.dart');
  assert.equal(method.matches[0].selectionRange.start.line, 2);
  const repository = await realpath(new URL('../../../../../../', import.meta.url));
  const source = join(repository, 'packages/muse_resource_center/lib/src/code_navigation.dart');
  const sourceBytes = await readFile(source), lines = sourceBytes.toString('utf8').split('\n');
  const sourceLine = lines.findIndex(line => line.includes('final ResourceVersion? version;'));
  assert.ok(sourceLine >= 0);
  const actual = { partition, generation: 1, root: repository, path: source };
  await codeNavigation(ctx, { ...actual, operation: 'enable' }, undefined, true);
  const { createHash } = await import('node:crypto');
  const actualResult = await codeNavigation(ctx, { ...actual, operation: 'definition',
    digest: createHash('sha256').update(sourceBytes).digest('hex'), line: sourceLine,
    character: lines[sourceLine].indexOf('ResourceVersion') + 2 }, undefined, true);
  assert.equal(actualResult.matches[0].label, 'packages/muse_resource_center/lib/src/model.dart');
  t.diagnostic(`real repository definition: ${actualResult.matches[0].label}:${actualResult.matches[0].selectionRange.start.line + 1}`);
  const presentation = 'desktop-presentation-1234', mobile = 'mobile-presentation-12345';
  for (const documentSession of [presentation, mobile]) await codeNavigation(ctx, { ...actual, operation: 'openDocument', documentSession }, undefined, true);
  const beforeClose = (await codeNavigation(ctx, { ...actual, operation: 'status' }, undefined, true)).instances;
  await codeNavigation(ctx, { ...actual, operation: 'closeDocument', documentSession: presentation }, undefined, true);
  assert.equal((await codeNavigation(ctx, { ...actual, operation: 'status' }, undefined, true)).instances, beforeClose);
  await codeNavigation(ctx, { ...actual, operation: 'closeDocument', documentSession: mobile }, undefined, true);
  assert.equal((await codeNavigation(ctx, { ...actual, operation: 'status' }, undefined, true)).instances, beforeClose - 1);
  await assert.rejects(codeNavigation(ctx, { ...actual, operation: 'definition', documentSession: mobile,
    digest: createHash('sha256').update(sourceBytes).digest('hex'), line: sourceLine, character: 10 }, undefined, true), /DOCUMENT_CLOSED/);

  await assert.rejects(call('definition', { digest: '0'.repeat(64), line: 2, character: 10 }), /VERSION_MISMATCH/);
  const disabled = await call('disable');
  assert.equal(disabled.enabled, false); assert.equal(disabled.instances, 0);
});
