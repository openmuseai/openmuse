import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { artifactSessionFor, verifiedArtifact, taskArtifactNames } from '../gateway.mjs';

const subject = '10000000-0000-4000-8000-000000000001';
const workspaceId = '20000000-0000-4000-8000-000000000001';
const image = 'sha256:' + 'd'.repeat(64);
test('artifact pilot is off by default and never selects another account or mutable image', () => {
  const config = { artifactPilot: { subject, image } };
  assert.deepEqual(artifactSessionFor(config,subject,workspaceId),{ image,workspaceId });
  assert.equal(artifactSessionFor({},subject,workspaceId),undefined);
  assert.equal(artifactSessionFor(config,workspaceId,workspaceId),undefined);
  assert.equal(artifactSessionFor({ artifactPilot:{subject,image:'latest'} },subject,workspaceId),undefined);
});
test('task pins the verified revision and ignores untrusted metadata', () => {
  const resourceRef = '1'.repeat(64), revision = '2'.repeat(64);
  const tenantId = createHash('sha256').update('openmuse-agent:' + subject).digest('hex');
  const resource = { workspaceId, tenantId, revision, resourceRef, mediaType:'application/pdf' };
  const check = (name, extra={}) => verifiedArtifact({ ...resource,...extra },resourceRef,{subject,workspaceId},JSON.stringify({ name,resourceRef,revision }));
  assert.equal(check('Guide.pdf').name,'Guide.pdf');
  assert.equal(check('../path').name,undefined);
  assert.equal(check('Guide.pdf',{tenantId:subject}),undefined);
  assert.equal(check('Guide.pdf',{workspaceId:subject}),undefined);
  assert.equal(check('Guide.pdf',{revision:'3'.repeat(64)}).name,undefined);
});

test('Bash footer preserves matching names on delivery and on historical reads only', () => {
  const resourceRef = '1'.repeat(64), revision = '2'.repeat(64);
  const tenantId = createHash('sha256').update('openmuse-agent:' + subject).digest('hex');
  const resource = { tenantId, workspaceId, resourceRef, revision, mediaType: 'application/pdf' };
  const receipt = JSON.stringify({ resourceRef, revision, name: 'Guide.pdf' });
  const text = receipt + '\n[Command finished with exit code 0]';
  assert.equal(verifiedArtifact(resource,resourceRef,{subject,workspaceId},text).name,'Guide.pdf');
  const ready = { method:'artifact.ready', params:{ resourceRef,revision } };
  const replay = (input, method = 'tool.result') =>
    taskArtifactNames([{ method, params:{ text:input } }, ready])[1].params.name;
  assert.equal(replay(text),'Guide.pdf');
  assert.equal(ready.params.name,undefined);
  assert.equal(replay(text,'assistant.text'),undefined);
  assert.equal(replay(text.replace('code 0','code 1')),undefined);
  assert.equal(replay(text.replace(revision,'3'.repeat(64))),undefined);
  assert.equal(replay(text.replace(resourceRef,'4'.repeat(64))),undefined);
});
