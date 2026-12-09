export function projectAgentFrame(frame) {
  if (frame.method === 'lease.closed') return { method: 'lease.closed' };
  if (frame.method === 'session.status') {
    const status = frame.params?.status;
    if (status === 'idle' || status?.type === 'idle' || status?.status === 'idle') return { method: 'session.idle' };
  }
  const event = frame.params?.event;
  if (frame.method !== 'session.event' || !event) return;
  const data = event.data ?? {};
  if (event.type === 'assistant/message') {
    const text = data.message?.content?.filter(block => block.type === 'text').map(block => block.text).join('');
    if (text) return { method: 'assistant.text', params: { text } };
  }
  if (event.type === 'tool/call') return { method: 'tool.call', params: {
    callId: String(data.callId ?? ''), name: String(data.name ?? 'Tool'),
    text: String(data.arguments ?? '').slice(0, 8192),
  } };
  if (event.type === 'tool/result') return { method: 'tool.result', params: {
    callId: String(data.message?.toolCallId ?? ''), failed: data.message?.isError === true,
    text: (data.message?.content ?? []).filter(block => block.type === 'text').map(block => block.text).join('\n').slice(0, 32768),
  } };
  if (event.type === 'turn/end' && data.reason?.kind === 'error') return { method: 'turn.failed' };
}

export function artifactRefs(text) {
  return [...new Set([...text.matchAll(/"resourceRef"\s*:\s*"([a-f0-9]{64})"/g)].map(match => match[1]))];
}
