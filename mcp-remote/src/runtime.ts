export interface Runtime {
  fetch: typeof fetch;
  now: () => number;
  log: (line: string) => void;
  callbackTimeoutMs: number;
  warmTimeoutMs: number;
  cacheReplyMaxBytes: number;
  cacheMaxBytes: number;
  loginDelayMs: number;
  sleep: (ms: number) => Promise<void>;
}

const defaults: Runtime = {
  fetch: (input, init) => globalThis.fetch(input, init),
  now: () => Date.now(),
  // eslint-disable-next-line no-console
  log: (line) => console.log(line),
  callbackTimeoutMs: 10_000,
  warmTimeoutMs: 10_000,
  cacheReplyMaxBytes: 8 * 1024 * 1024,
  cacheMaxBytes: 200 * 1024 * 1024,
  loginDelayMs: 500,
  sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
};

export const runtime: Runtime = { ...defaults };

export function resetRuntime(): void {
  Object.assign(runtime, defaults);
}

export type LogFields = Record<string, string | number | boolean | undefined>;

export function logEvent(fields: LogFields): void {
  const parts: string[] = [];
  for (const [key, value] of Object.entries(fields)) {
    if (value !== undefined) parts.push(`${key}=${String(value).replace(/[^A-Za-z0-9_./:-]/g, '_')}`);
  }
  runtime.log(parts.join(' '));
}
