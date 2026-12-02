import { PassThrough, type Readable, type Writable } from 'node:stream';
import { isJSONRPCNotification, isJSONRPCRequest, isJSONRPCResponse, type McpServer, type RequestId } from '@modelcontextprotocol/server';
import { StdioServerTransport } from '@modelcontextprotocol/server/stdio';

export const DRAIN_TIMEOUT_MS = 10_000;

export type CloseReason = 'drained' | 'timeout' | 'transport_closed';

export interface StdioOptions {
  input?: Readable;
  output?: Writable;
  drainTimeoutMs?: number;
}

export function flush(stream: Writable): Promise<void> {
  if (stream.writableEnded || stream.destroyed) return Promise.resolve();
  return new Promise((resolve) => {
    stream.write('', () => resolve());
  });
}

function ended(stream: Readable): Promise<void> {
  if (stream.readableEnded || stream.destroyed) return Promise.resolve();
  return new Promise((resolve) => {
    stream.once('end', resolve);
    stream.once('close', resolve);
    stream.once('error', () => resolve());
  });
}

export async function connectStdio(
  server: McpServer,
  options: StdioOptions = {},
): Promise<{ closed: Promise<{ reason: CloseReason; unfinished: number }> }> {
  const input = options.input ?? process.stdin;
  const output = options.output ?? process.stdout;
  const drainTimeoutMs = options.drainTimeoutMs ?? DRAIN_TIMEOUT_MS;
  const wire = new PassThrough();
  const transport = new StdioServerTransport(wire, output);
  const pending = new Set<RequestId>();
  let idle: () => void = () => {};
  const forget = (id: RequestId) => {
    pending.delete(id);
    if (pending.size === 0) idle();
  };

  let transportClosed = false;
  let onTransportClose: () => void = () => {};
  const closedByTransport = new Promise<CloseReason>((resolve) => {
    onTransportClose = () => {
      transportClosed = true;
      resolve('transport_closed');
    };
  });
  transport.onclose = () => onTransportClose();
  transport.onmessage = (message) => {
    if (isJSONRPCRequest(message)) pending.add(message.id);
    else if (isJSONRPCNotification(message) && message.method === 'notifications/cancelled') {
      const requestId = (message.params as { requestId?: RequestId } | undefined)?.requestId;
      if (requestId !== undefined) forget(requestId);
    }
  };
  const send = transport.send.bind(transport);
  transport.send = async (message) => {
    try {
      await send(message);
    } finally {
      if (isJSONRPCResponse(message) && message.id !== undefined) forget(message.id);
    }
  };

  const inputEnded = ended(input);
  input.pipe(wire, { end: false });
  await server.connect(transport);

  const drain = async (): Promise<{ reason: CloseReason; unfinished: number }> => {
    await Promise.race([inputEnded, closedByTransport]);
    input.unpipe(wire);
    if (!transportClosed) wire.write('\n');
    let timer: NodeJS.Timeout | undefined;
    const deadline = new Promise<CloseReason>((resolve) => {
      timer = setTimeout(() => resolve('timeout'), drainTimeoutMs);
    });
    await new Promise((resolve) => setImmediate(resolve));
    let reason: CloseReason = transportClosed ? 'transport_closed' : 'drained';
    if (reason === 'drained' && pending.size > 0) {
      const settled = new Promise<CloseReason>((resolve) => {
        idle = () => resolve('drained');
      });
      reason = await Promise.race([settled, deadline, closedByTransport]);
    }
    const unfinished = pending.size;
    if (reason === 'drained') {
      reason = await Promise.race([flush(output).then((): CloseReason => 'drained'), deadline, closedByTransport]);
    }
    clearTimeout(timer);
    await server.close();
    return { reason, unfinished };
  };

  return { closed: drain() };
}
