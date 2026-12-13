export interface Runtime {
  fetch: typeof fetch;
  now: () => number;
  log: (line: string) => void;
  callbackTimeoutMs: number;
}

const defaults: Runtime = {
  fetch: (input, init) => globalThis.fetch(input, init),
  now: () => Date.now(),
  // eslint-disable-next-line no-console
  log: (line) => console.log(line),
  callbackTimeoutMs: 10_000,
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
