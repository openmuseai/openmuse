import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import { open, realpath } from 'node:fs/promises';
import { basename, extname, resolve, sep } from 'node:path';
import PptxGenJS from 'pptxgenjs';

const mime = {
  '.pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  '.pdf': 'application/pdf',
};
const limit = 8 * 1024 * 1024;

async function slides(source) {
  const pages = JSON.parse(source);
  if (!Array.isArray(pages) || !pages.length || pages.length > 30) throw Error('INVALID_SLIDES');
  const deck = new PptxGenJS();
  deck.layout = 'LAYOUT_WIDE';
  for (const [index, page] of pages.entries()) {
    const { title, body = '' } = page;
    if (typeof title !== 'string' || !title.trim() || title.length > 120 ||
        typeof body !== 'string' || body.length > 1200) throw Error('INVALID_SLIDE_TEXT');
    const slide = deck.addSlide();
    slide.background = { color: index ? 'F3F7F7' : '103B3A' };
    const text = { fontFace: 'Microsoft YaHei', x: 1, w: 11.2, margin: 0, fit: 'shrink' };
    slide.addText(String(index + 1).padStart(2, '0'), { ...text, y: 0.75, h: 0.5, fontSize: 18, color: index ? '14736E' : '95E4C1' });
    slide.addText(title, { ...text, y: 1.75, h: 1.45, fontSize: 42, bold: true, color: index ? '103B3A' : 'FFFFFF' });
    slide.addText(body, { ...text, y: 3.45, h: 3.25, fontSize: 23, color: index ? '365A59' : 'CFEBE8', valign: 'top' });
  }
  return deck.write({ outputType: 'nodebuffer' });
}

export async function publish(operation, name, input, env = process.env) {
  if (operation !== 'slides' && operation !== 'present') throw Error('INVALID_OPERATION');
  const workspaceId = env.OPENMUSE_WORKSPACE_ID;
  if (!workspaceId || !env.OPENMUSE_CAPABILITY) throw Error('NO_LEASE');
  const root = await realpath(env.AGENT_WORKSPACE || '/workspace');
  const mediaType = mime[extname(name).toLowerCase()];
  if (!mediaType || name !== basename(name) || name.startsWith('.') || name.length > 128 ||
      /[\\/:\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(name)) throw Error('INVALID_NAME');
  const path = resolve(root, name);
  if (!path.startsWith(root + sep)) throw Error('INVALID_NAME');
  if (operation === 'slides') {
    if (!name.toLowerCase().endsWith('.pptx')) throw Error('INVALID_TYPE');
    const data = await slides(input);
    const output = await open(path, 'wx', 0o600);
    try { await output.writeFile(data); } finally { await output.close(); }
  }
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  let bytes;
  try {
    const stat = await handle.stat();
    if (!stat.isFile() || !stat.size || stat.size > limit || stat.nlink !== 1) throw Error('INVALID_FILE');
    bytes = Buffer.alloc(stat.size);
    const { bytesRead } = await handle.read(bytes);
    if (bytesRead !== stat.size) throw Error('SHORT_READ');
  } finally { await handle.close(); }
  const response = await fetch(new URL('/v1/resources', env.OPENMUSE_ENDPOINT), {
    method: 'POST', redirect: 'error', signal: AbortSignal.timeout(15000),
    headers: { authorization: 'Bearer ' + env.OPENMUSE_CAPABILITY, 'content-type': 'application/json' },
    body: JSON.stringify({ workspaceId, mediaType, contentBase64: bytes.toString('base64') }),
  });
  if (!response.ok) throw Error('PUBLISH_REJECTED');
  const { resource } = await response.json();
  if (resource?.workspaceId !== workspaceId || resource.mediaType !== mediaType || resource.size !== bytes.length ||
      !/^[a-f0-9]{64}$/.test(resource.resourceRef) ||
      resource.revision !== createHash('sha256').update(bytes).digest('hex')) throw Error('INVALID_RECEIPT');
  return { resourceRef: resource.resourceRef, revision: resource.revision, name };
}
