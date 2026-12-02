import { PassThrough, type Readable, type Writable } from 'node:stream';
import { isJSONRPCNotification, isJSONRPCRequest, isJSONRPCResponse, type McpServer, type RequestId } from '@modelcontextprotocol/server';
import { StdioServerTransport } from '@modelcontextprotocol/server/stdio';

export const DRAIN_TIMEOUT_MS = 10_000;

export interface StdioOptions {
  input?: Readable;
  output?: Writable;
  drainTimeoutMs?: number;
}

export interface StdioSession {
  closed: Promise<{ unfinished: number }>;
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

export async function connectStdio(server: McpServer, options: StdioOptions = {}): Promise<StdioSession> {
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

  let transportClosed: () => void = () => {};
  const closedByTransport = new Promise<void>((resolve) => {
    transportClosed = resolve;
  });
  transport.onclose = () => transportClosed();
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

  const drain = async (): Promise<{ unfinished: number }> => {
    await Promise.race([inputEnded, closedByTransport]);
    await new Promise((resolve) => setImmediate(resolve));
    if (pending.size > 0) {
      let timer: NodeJS.Timeout | undefined;
      await Promise.race([
        new Promise<void>((resolve) => {
          idle = resolve;
        }),
        new Promise<void>((resolve) => {
          timer = setTimeout(resolve, drainTimeoutMs);
        }),
        closedByTransport,
      ]);
      clearTimeout(timer);
    }
    const unfinished = pending.size;
    input.unpipe(wire);
    await flush(output);
    await server.close();
    return { unfinished };
  };

  return { closed: drain() };
}
