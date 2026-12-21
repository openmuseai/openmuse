#!/usr/bin/env node
// Thin Bash/MCP adapter: all authorization and domain work stays in the service.
import { randomUUID } from 'node:crypto';
const [operation, resourceRef, expectedRevision, rawArguments = '{}'] = process.argv.slice(2);
if (operation === 'slides' || operation === 'present') {
  try {
    const { publish } = await import('./tools/office/publish.mjs');
    console.log(JSON.stringify(await publish(operation, resourceRef, expectedRevision)));
  } catch {
    console.error(JSON.stringify({ error: 'ARTIFACT_PUBLISH_FAILED' }));
    process.exitCode = 1;
  }
} else try {
  const methods = { inspect: ['com.openmuse.office-docx', 'inspect'], replace: ['com.openmuse.office-docx', 'replace-paragraphs'], digest: ['com.openmuse.file-digest', 'sha256'] };
  if (!methods[operation] || !resourceRef || !expectedRevision) throw Error('USAGE: openmuse <inspect|replace|digest> <resourceRef> <revision> [arguments-json]');
  const endpoint = new URL(process.env.OPENMUSE_ENDPOINT);
  if (!['http:', 'https:'].includes(endpoint.protocol) || endpoint.username || endpoint.password) throw Error('INVALID_ENDPOINT');
  const [pluginId, method] = methods[operation];
  const response = await fetch(new URL('/v1/calls', endpoint), { method: 'POST', signal: AbortSignal.timeout(15000), headers: { 'content-type': 'application/json', authorization: `Bearer ${process.env.OPENMUSE_CAPABILITY}` }, body: JSON.stringify({ protocolMajor: 1, requestId: randomUUID(), idempotencyKey: process.env.OPENMUSE_IDEMPOTENCY_KEY || randomUUID(), pluginId, method, resourceRef, expectedRevision, arguments: JSON.parse(rawArguments) }) });
  const result = await response.json();
  process.stdout.write(JSON.stringify(result) + '\n');
  if (!response.ok) process.exitCode = 1;
} catch (error) { process.stderr.write(JSON.stringify({ error: error.message }) + '\n'); process.exitCode = 1; }
