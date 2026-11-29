#!/usr/bin/env node
import { readFileSync } from 'node:fs';
import { StdioServerTransport } from '@modelcontextprotocol/server/stdio';
import { ConfigError, HELP_TEXT, parseConfig, type ServeConfig } from './config.js';
import { createServer, stderrLogger } from './server.js';
import { LocalSource } from './sources/local.js';
import { SourceError } from './sources/source.js';

function packageVersion(): string {
  const pkg = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')) as { version: string };
  return pkg.version;
}

async function check(config: ServeConfig): Promise<number> {
  const source = new LocalSource(config.path, config.subdir);
  try {
    const root = await source.describe();
    const days = await source.listDays();
    if (days.length === 0) {
      stderrLogger(`no exported days in ${root}`);
      return 1;
    }
    stderrLogger(`data folder: ${root}`);
    stderrLogger(`first day: ${days[0]}, last day: ${days[days.length - 1]}, days: ${days.length}`);
    return 0;
  } catch (error) {
    if (error instanceof SourceError) {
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
      const source = new LocalSource(config.path, config.subdir);
      const server = createServer({ source, serverVersion: version, maxResultChars: config.maxResultChars });
      await server.connect(new StdioServerTransport());
      stderrLogger(`serving ${config.path} over stdio`);
      return undefined;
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
