import { sha256Hex } from '../crypto.js';

export const GITHUB_API = 'https://api.github.com';

export interface WarmConfig {
  repo: string;
  token: string;
  ref?: string;
  subdir?: string;
  budget: number;
}

export function githubHeaders(token: string): Record<string, string> {
  return {
    Accept: 'application/vnd.github+json',
    Authorization: `Bearer ${token}`,
    'User-Agent': 'pulsecommit-mcp',
    'X-GitHub-Api-Version': '2022-11-28',
  };
}

export function repoPath(repo: string): string {
  return repo.split('/').map(encodeURIComponent).join('/');
}

export function decodeBlobEnvelope(text: string): string | undefined {
  let envelope: { content?: unknown; encoding?: unknown };
  try {
    envelope = JSON.parse(text) as { content?: unknown; encoding?: unknown };
  } catch {
    return undefined;
  }
  if (typeof envelope?.content !== 'string') return undefined;
  if (envelope.encoding === 'base64') return Buffer.from(envelope.content, 'base64').toString('utf8');
  if (envelope.encoding === 'utf-8') return envelope.content;
  return undefined;
}

const TREE_ENTRY = /\{[^{}]*\}/g;
const SUMMARY_PATH = /"path"\s*:\s*"((?:[^"\\/]+\/)*)\d{4}-\d{2}-\d{2}\/summary\.json"/;
const ENTRY_SHA = /"sha"\s*:\s*"([0-9a-f]{40}(?:[0-9a-f]{24})?)"/;
const ENTRY_BLOB = /"type"\s*:\s*"blob"/;

export function treeTruncated(treeText: string): boolean {
  return /"truncated"\s*:\s*true/.test(treeText);
}

export function summaryShas(treeText: string, subdir?: string): string[] {
  const prefix = subdir === undefined ? undefined : `${subdir.split('/').filter((part) => part !== '' && part !== '.').join('/')}/`.replace(/^\/$/, '');
  const found = new Set<string>();
  for (const entry of treeText.match(TREE_ENTRY) ?? []) {
    const path = SUMMARY_PATH.exec(entry);
    if (!path || !ENTRY_BLOB.test(entry)) continue;
    if (prefix !== undefined && path[1] !== prefix) continue;
    const sha = ENTRY_SHA.exec(entry)?.[1];
    if (sha !== undefined) found.add(sha);
  }
  return [...found];
}

export function sourceFingerprint(repo: string, ref: string | undefined, subdir: string | undefined): string {
  return `github:${sha256Hex(JSON.stringify([repo, ref ?? null, subdir ?? null])).slice(0, 32)}`;
}

export const DEMO_FINGERPRINT = 'demo';
