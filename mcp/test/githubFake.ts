import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import path from 'node:path';

export const FAKE_REPO = 'octo/health';
export const FAKE_TOKEN = 'github_pat_FAKE0123456789abcdefTOKEN';

export interface RecordedRequest {
  method: string;
  url: string;
  headers: Record<string, string>;
  redirect?: string;
}

export interface FakeGitHub {
  fetch: typeof fetch;
  requests: RecordedRequest[];
  rootSha: string;
  respond?: (request: RecordedRequest) => Response | undefined;
  count(kind: 'repo' | 'tree' | 'subtree' | 'blob'): number;
  reset(): void;
}

interface Node {
  type: 'blob' | 'tree';
  sha: string;
  content?: Buffer;
  children?: Map<string, Node>;
}

function gitSha(kind: string, body: Buffer): string {
  return createHash('sha1').update(Buffer.concat([Buffer.from(`${kind} ${body.length}\0`), body])).digest('hex');
}

function buildNode(dir: string): Node {
  const children = new Map<string, Node>();
  for (const entry of readdirSync(dir, { withFileTypes: true }).sort((a, b) => (a.name < b.name ? -1 : 1))) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) children.set(entry.name, buildNode(full));
    else if (entry.isFile()) {
      const content = readFileSync(full);
      children.set(entry.name, { type: 'blob', sha: gitSha('blob', content), content });
    }
  }
  const listing = [...children].map(([name, node]) => `${node.type} ${node.sha} ${name}`).join('\n');
  return { type: 'tree', sha: gitSha('tree', Buffer.from(listing)), children };
}

function flatten(node: Node, prefix: string, out: Record<string, unknown>[], sizes = true): void {
  for (const [name, child] of node.children ?? []) {
    const p = prefix ? `${prefix}/${name}` : name;
    out.push({ path: p, mode: child.type === 'tree' ? '040000' : '100644', type: child.type, sha: child.sha, ...(sizes && child.content ? { size: child.content.length } : {}) });
    if (child.type === 'tree') flatten(child, p, out, sizes);
  }
}

function index(node: Node, objects: Map<string, Node>): void {
  objects.set(node.sha, node);
  for (const child of node.children?.values() ?? []) index(child, objects);
}

function json(body: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json', ...headers } });
}

export function fakeGitHub(root: string, options: { truncated?: boolean; defaultBranch?: string; mount?: string; extraItems?: Record<string, unknown>[]; omitSizes?: boolean } = {}): FakeGitHub {
  let tree = buildNode(root);
  if (options.mount) {
    for (const segment of options.mount.split('/').reverse()) {
      const children = new Map([[segment, tree]]);
      tree = { type: 'tree', sha: gitSha('tree', Buffer.from(`${segment} ${tree.sha}`)), children };
    }
  }
  const objects = new Map<string, Node>();
  index(tree, objects);
  const branch = options.defaultBranch ?? 'main';
  const etag = `"${tree.sha}"`;
  const base = `https://api.github.com/repos/${FAKE_REPO}`;

  const fake: FakeGitHub = {
    requests: [],
    rootSha: tree.sha,
    count(kind) {
      return fake.requests.filter((r) => classify(r.url) === kind).length;
    },
    reset() {
      fake.requests.length = 0;
    },
    fetch: (async (input: string | URL | Request, init?: RequestInit) => {
      const url = String(input);
      const headers = Object.fromEntries(Object.entries((init?.headers ?? {}) as Record<string, string>));
      const request: RecordedRequest = { method: init?.method ?? 'GET', url, headers, redirect: init?.redirect };
      fake.requests.push(request);
      const custom = fake.respond?.(request);
      if (custom) return custom;
      if (headers.Authorization !== `Bearer ${FAKE_TOKEN}`) return json({ message: 'Bad credentials' }, 401);
      if (url === base) return json({ full_name: FAKE_REPO, default_branch: branch });
      if (url === `${base}/git/trees/${encodeURIComponent(branch)}?recursive=1`) {
        if (headers['If-None-Match'] === etag) return new Response(null, { status: 304, headers: { etag } });
        const items: Record<string, unknown>[] = [];
        flatten(tree, '', items, options.omitSizes !== true);
        items.push(...(options.extraItems ?? []));
        return json({ sha: tree.sha, tree: options.truncated ? items.slice(0, 5) : items, truncated: options.truncated === true }, 200, { etag });
      }
      const subtree = url.match(/\/git\/trees\/([0-9a-f]{40})$/);
      if (subtree && url.startsWith(base)) {
        const node = objects.get(subtree[1] as string);
        if (node?.type !== 'tree') return json({ message: 'Not Found' }, 404);
        const items = [...(node.children ?? [])].map(([name, child]) => ({
          path: name,
          mode: child.type === 'tree' ? '040000' : '100644',
          type: child.type,
          sha: child.sha,
          ...(options.omitSizes !== true && child.content ? { size: child.content.length } : {}),
        }));
        return json({ sha: node.sha, tree: items, truncated: false });
      }
      const blob = url.match(/\/git\/blobs\/([0-9a-f]{40})$/);
      if (blob && url.startsWith(base)) {
        const node = objects.get(blob[1] as string);
        if (node?.type !== 'blob' || !node.content) return json({ message: 'Not Found' }, 404);
        return json({ sha: node.sha, size: node.content.length, encoding: 'base64', content: node.content.toString('base64') });
      }
      return json({ message: 'Not Found' }, 404);
    }) as typeof fetch,
  };
  return fake;
}

function classify(url: string): 'repo' | 'tree' | 'subtree' | 'blob' | 'other' {
  if (url.includes('/git/blobs/')) return 'blob';
  if (url.includes('?recursive=1')) return 'tree';
  if (url.includes('/git/trees/')) return 'subtree';
  if (/\/repos\/[^/]+\/[^/]+$/.test(url)) return 'repo';
  return 'other';
}
