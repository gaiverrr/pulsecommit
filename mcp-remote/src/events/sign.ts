import { decodeBase64Strict, hmacSha256Base64 } from '../crypto.js';

const SECRET_PREFIX = 'whsec_';
export const MIN_SECRET_BYTES = 24;
export const MAX_SECRET_BYTES = 64;

export function secretKey(secret: unknown): Uint8Array | undefined {
  if (typeof secret !== 'string' || !secret.startsWith(SECRET_PREFIX)) return undefined;
  const key = decodeBase64Strict(secret.slice(SECRET_PREFIX.length));
  if (!key || key.byteLength < MIN_SECRET_BYTES || key.byteLength > MAX_SECRET_BYTES) return undefined;
  return key;
}

export function sign(secret: string, id: string, timestampSeconds: number, body: string): string {
  const key = secretKey(secret);
  if (!key) throw new Error('invalid signing secret');
  return `v1,${hmacSha256Base64(key, `${id}.${timestampSeconds}.${body}`)}`;
}

export function signedHeaders(input: {
  id: string;
  subscriptionId: string;
  timestampSeconds: number;
  body: string;
  secrets: string[];
}): Record<string, string> {
  return {
    'Content-Type': 'application/json',
    'webhook-id': input.id,
    'webhook-timestamp': String(input.timestampSeconds),
    'webhook-signature': input.secrets.map((secret) => sign(secret, input.id, input.timestampSeconds, input.body)).join(' '),
    'X-MCP-Subscription-Id': input.subscriptionId,
  };
}
