import { createMcpHandler, type McpHttpHandler } from '@modelcontextprotocol/server';
import { createServer, type ServerOptions } from './server.js';

export type { McpHttpHandler };

export interface HttpHandlerOptions {
  extraCapabilities?: Record<string, Record<string, unknown>>;
  onerror?: (error: Error) => void;
}

type CapabilityRegistry = { registerCapabilities(capabilities: Record<string, unknown>): void };

export function createHttpHandler(
  serverOptions: () => ServerOptions | Promise<ServerOptions>,
  options: HttpHandlerOptions = {},
): McpHttpHandler {
  return createMcpHandler(
    async () => {
      const server = createServer(await serverOptions());
      if (options.extraCapabilities) {
        (server.server as unknown as CapabilityRegistry).registerCapabilities(options.extraCapabilities);
      }
      return server;
    },
    { onerror: options.onerror },
  );
}
