import { decodeBase64Strict, equalBytesConstantTime } from './crypto.js';

export const MIN_ITERATIONS = 100_000;
export const MAX_ITERATIONS = 1_000_000;
export const MIN_CHOSEN_LENGTH = 24;
const MIN_SALT_BYTES = 16;
const HASH_BYTES = 32;

interface ParsedHash {
  iterations: number;
  salt: Uint8Array;
  hash: Uint8Array;
}

function strongEnough(kind: string): boolean {
  if (kind === 'generated') return true;
  const chosen = /^chosen-([1-9][0-9]{1,3})$/.exec(kind);
  return chosen !== null && Number(chosen[1]) >= MIN_CHOSEN_LENGTH;
}

export function parsePassphraseHash(value: string | undefined): ParsedHash | undefined {
  if (typeof value !== 'string') return undefined;
  const parts = value.trim().split('$');
  if (parts.length !== 5 || parts[0] !== 'pbkdf2-sha256') return undefined;
  if (!/^[1-9][0-9]{5,6}$/.test(parts[1] as string)) return undefined;
  const iterations = Number(parts[1]);
  const salt = decodeBase64Strict(parts[2] as string);
  const hash = decodeBase64Strict(parts[3] as string);
  if (iterations < MIN_ITERATIONS || iterations > MAX_ITERATIONS || !salt || !hash) return undefined;
  if (salt.byteLength < MIN_SALT_BYTES || hash.byteLength !== HASH_BYTES) return undefined;
  if (!strongEnough(parts[4] as string)) return undefined;
  return { iterations, salt, hash };
}

export function ownerConfigured(value: string | undefined): boolean {
  return parsePassphraseHash(value) !== undefined;
}

export async function verifyPassphrase(stored: string | undefined, passphrase: string): Promise<boolean> {
  const parsed = parsePassphraseHash(stored);
  if (!parsed) return false;
  try {
    const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(passphrase.normalize('NFKC')), 'PBKDF2', false, ['deriveBits']);
    const derived = await crypto.subtle.deriveBits(
      { name: 'PBKDF2', hash: 'SHA-256', salt: parsed.salt, iterations: parsed.iterations },
      key,
      HASH_BYTES * 8,
    );
    return equalBytesConstantTime(new Uint8Array(derived), parsed.hash);
  } catch {
    return false;
  }
}
