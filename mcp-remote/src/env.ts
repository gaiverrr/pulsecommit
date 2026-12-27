import type { OAuthHelpers } from '@cloudflare/workers-oauth-provider';
import type { PulseState } from './state.js';

export interface Env {
  OAUTH_KV: KVNamespace;
  STATE: DurableObjectNamespace<PulseState>;
  OAUTH_PROVIDER: OAuthHelpers;
  PUBLIC_URL?: string;
  OWNER_PASSPHRASE_HASH?: string;
  INGEST_TOKEN?: string;
  GITHUB_REPO?: string;
  GITHUB_TOKEN?: string;
  GITHUB_REF?: string;
  SUBDIR?: string;
  SUBREQUEST_BUDGET?: string;
}

export const OWNER = 'owner';
export const SERVER_VERSION = '0.1.0';
export const STATE_OBJECT = 'state';

export function stateStub(env: Env): DurableObjectStub<PulseState> {
  return env.STATE.get(env.STATE.idFromName(STATE_OBJECT));
}

const LOCAL_HOSTS = new Set(['localhost', '127.0.0.1', '[::1]']);

export function publicOrigin(env: Env, request: Request): string | undefined {
  const configured = env.PUBLIC_URL?.trim();
  if (configured) return new URL(configured).origin;
  const url = new URL(request.url);
  return LOCAL_HOSTS.has(url.hostname) ? url.origin : undefined;
}
