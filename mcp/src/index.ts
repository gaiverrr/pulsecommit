#!/usr/bin/env node
import { readFileSync } from 'node:fs';
import { ConfigError, HELP_TEXT, parseConfig, type ServeConfig } from './config.js';
import { ToolError } from './errors.js';
import { createServer, stderrLogger } from './server.js';
import { GitHubSource } from './sources/github.js';
import { LocalSource } from './sources/local.js';
import { type ExportSource, SourceError } from './sources/source.js';
import { connectStdio, DRAIN_TIMEOUT_MS, flush } from './stdio.js';

const EXIT_GRACE_MS = 1_000;

function packageVersion(): string {
  const pkg = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as { version: string };
  return pkg.version;
}

function createSource(config: ServeConfig): ExportSource {
  if (config.github) return new GitHubSource({ ...config.github, subdir: config.subdir });
  return new LocalSource(config.path as string, config.subdir);
}

async function check(config: ServeConfig): Promise<number> {
  const source = createSource(config);
  try {
    const root = await source.describe();
    const days = await source.listDays();
    if (days.length === 0) {
      stderrLogger(`no exported days in ${root}`);
      return 1;
    }
    stderrLogger(`${config.github ? 'data' : 'data folder'}: ${root}`);
    stderrLogger(`first day: ${days[0]}, last day: ${days[days.length - 1]}, days: ${days.length}`);
    return 0;
  } catch (error) {
    if (error instanceof SourceError || error instanceof ToolError) {
      stderrLogger(`${error.message} ${error.hint}`);
      return 1;
    }
    throw error;
  }
}

async function main(): Promise<number | undefined> {
  let config;
  try {
    config = parseConfig(process.argv.slice(2), process.env);
  } catch (error) {
    if (error instanceof ConfigError) {
      stderrLogger(error.message);
      return 2;
    }
    throw error;
  }
  const version = packageVersion();
  switch (config.mode) {
    case 'help':
      process.stdout.write(HELP_TEXT);
      return 0;
    case 'version':
      process.stdout.write(`${version}\n`);
      return 0;
    case 'check':
      return check(config);
    case 'serve': {
      const source = createSource(config);
      const server = createServer({ source, serverVersion: version, maxResultChars: config.maxResultChars });
      const session = await connectStdio(server);
      stderrLogger(`serving ${config.github ? `${config.github.repo} from api.github.com` : config.path} over stdio`);
      const { reason, unfinished } = await session.closed;
      if (reason === 'transport_closed') stderrLogger(`connection closed; ${unfinished} unfinished request(s) dropped`);
      else if (reason === 'timeout' && unfinished > 0) stderrLogger(`stdin closed; ${unfinished} unfinished request(s) dropped after ${DRAIN_TIMEOUT_MS} ms`);
      else if (reason === 'timeout') stderrLogger(`stdin closed; stdout not flushed within ${DRAIN_TIMEOUT_MS} ms`);
      setTimeout(() => process.exit(0), EXIT_GRACE_MS).unref();
      await flush(process.stdout);
      await flush(process.stderr);
      process.exit(0);
    }
  }
}

main().then(
  (code) => {
    if (code !== undefined) process.exitCode = code;
  },
  (error: unknown) => {
    stderrLogger(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  },
);
