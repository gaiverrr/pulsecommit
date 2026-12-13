import { cloudflareTest } from '@cloudflare/vitest-plugin';
import { defineConfig } from 'vitest/config';

export const TEST_PASSPHRASE = 'correct horse battery staple';
export const TEST_INGEST_TOKEN = 'synthetic-ingest-token-0123456789abcdef';

export default defineConfig({
  plugins: [
    cloudflareTest({
      wrangler: { configPath: './wrangler.toml' },
      miniflare: {
        bindings: {
          PUBLIC_URL: 'https://mcp.example.com',
          OWNER_PASSPHRASE_HASH: 'pbkdf2-sha256$100000$l5YwABKfgo0/i5XiTTscDQ==$SAkDVL6piLABSOtW4MXWUcIDc0hzMDnInNNNYbrN2nM=$chosen-28',
          INGEST_TOKEN: TEST_INGEST_TOKEN,
        },
      },
    }),
  ],
  test: {
    include: ['test/**/*.test.ts'],
    testTimeout: 20000,
    fileParallelism: false,
  },
});
