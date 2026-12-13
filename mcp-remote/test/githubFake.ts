import { createHash } from 'node:crypto';
import { DEMO_FILES } from '../src/generated/demo-data';
import type { Recorded } from './helpers';

export const FAKE_REPO = 'octo/health';
export const FAKE_GITHUB_TOKEN = 'github_pat_SYNTHETIC0123456789abcdefTOKEN';

function sha1(text: string): string {
  return createHash('sha1').update(text, 'utf8').digest('hex');
}

function blobSha(content: string): string {
  const bytes = new TextEncoder().encode(content);
  return createHash('sha1').update(`blob ${bytes.byteLength}\0`).update(bytes).digest('hex');
}

export interface FakeGitHub {
  files: Record<string, string>;
  respond(call: Recorded): Response;
  count(kind: 'tree' | 'blob' | 'repo'): number;
  requests: Recorded[];
  failBlobs?: number;
}

export function fakeGitHub(initial: Record<string, string> = DEMO_FILES): FakeGitHub {
  const fake: FakeGitHub = {
    files: { ...initial },
    requests: [],
    count(kind) {
      const pattern = kind === 'tree' ? /\/git\/trees\// : kind === 'blob' ? /\/git\/blobs\// : /\/repos\/[^/]+\/[^/]+$/;
      return fake.requests.filter((request) => pattern.test(request.url)).length;
    },
    respond(call) {
      fake.requests.push(call);
      if (call.headers.authorization !== `Bearer ${FAKE_GITHUB_TOKEN}`) return Response.json({ message: 'Bad credentials' }, { status: 401 });
      const path = new URL(call.url).pathname;
      if (path === `/repos/${FAKE_REPO}`) return Response.json({ default_branch: 'main' });
      if (path === `/repos/${FAKE_REPO}/git/trees/main`) {
        const tree: Record<string, unknown>[] = [];
        const dirs = new Set<string>();
        for (const [file, content] of Object.entries(fake.files)) {
          const parts = file.split('/');
          for (let i = 1; i < parts.length; i++) dirs.add(parts.slice(0, i).join('/'));
          tree.push({ path: file, mode: '100644', type: 'blob', sha: blobSha(content), size: new TextEncoder().encode(content).byteLength });
        }
        for (const dir of dirs) tree.push({ path: dir, mode: '040000', type: 'tree', sha: sha1(`tree:${dir}`) });
        return Response.json({ sha: sha1(JSON.stringify(Object.keys(fake.files).sort())), tree, truncated: false });
      }
      const blob = /\/git\/blobs\/([0-9a-f]{40})$/.exec(path)?.[1];
      if (blob !== undefined) {
        if (fake.failBlobs !== undefined && fake.failBlobs > 0) {
          fake.failBlobs -= 1;
          return Response.json({ message: 'boom' }, { status: 500 });
        }
        const content = Object.values(fake.files).find((candidate) => blobSha(candidate) === blob);
        if (content === undefined) return Response.json({ message: 'Not Found' }, { status: 404 });
        return Response.json({ sha: blob, size: content.length, encoding: 'base64', content: Buffer.from(content, 'utf8').toString('base64') });
      }
      return Response.json({ message: 'Not Found' }, { status: 404 });
    },
  };
  return fake;
}
