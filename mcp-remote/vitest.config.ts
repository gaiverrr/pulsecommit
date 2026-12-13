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
          OWNER_PASSPHRASE_HASH: 'pbkdf2-sha256$100000$UhlrnhsCfZ9HRXcng5ugxg==$utvx+sj7Pd5atnVPPQtSt+DQmO6yhpl9lIr8d0xRoVw=',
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
