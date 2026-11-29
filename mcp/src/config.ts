import { isValidGitHubRef, isValidGitHubRepo } from './sources/github.js';

export const DEFAULT_MAX_RESULT_CHARS = 40_000;

export interface GitHubConfig {
  repo: string;
  token: string;
  ref?: string;
}

export interface ServeConfig {
  mode: 'serve' | 'check';
  path?: string;
  github?: GitHubConfig;
  subdir?: string;
  maxResultChars: number;
}

export type Config = { mode: 'help' } | { mode: 'version' } | ServeConfig;

export class ConfigError extends Error {}

const VALUE_FLAGS = new Set(['--path', '--subdir', '--github-repo', '--github-ref']);

export const HELP_TEXT = `pulsecommit-mcp - read-only MCP server for a Pulse Commit Apple Health export (stdio).

Usage:
  pulsecommit-mcp [--path <folder>] [--subdir <folder>]
  pulsecommit-mcp --github-repo <owner/repo> [--github-ref <branch>] [--subdir <folder>]
  pulsecommit-mcp --check      load the export, print the first and last day to stderr, exit
  pulsecommit-mcp --version
  pulsecommit-mcp --help

Environment:
  PULSECOMMIT_PATH               export folder (a clone of the export repository); same as --path
  PULSECOMMIT_GITHUB_REPO        owner/repo of the export repository; same as --github-repo
  PULSECOMMIT_GITHUB_TOKEN       fine-grained token with Contents: Read-only on that repository; environment only
  PULSECOMMIT_GITHUB_REF         branch or tag; default: the repository's default branch; same as --github-ref
  PULSECOMMIT_SUBDIR             folder that holds the YYYY-MM-DD folders; default: auto-detect; same as --subdir
  PULSECOMMIT_MAX_RESULT_CHARS   largest tool result in characters; default ${DEFAULT_MAX_RESULT_CHARS}

Set either PULSECOMMIT_PATH or PULSECOMMIT_GITHUB_REPO, not both.
The local source reads files only, never runs git and makes no network requests.
The GitHub source sends only GET requests to api.github.com.
`;

export function parseConfig(argv: string[], env: NodeJS.ProcessEnv): Config {
  const flags = new Map<string, string>();
  const switches = new Set<string>();
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i] as string;
    const eq = arg.indexOf('=');
    const name = eq === -1 ? arg : arg.slice(0, eq);
    if (name.startsWith('--github-token') || name.startsWith('--token')) {
      throw new ConfigError('The token is read from PULSECOMMIT_GITHUB_TOKEN only, never from a flag.');
    }
    if (VALUE_FLAGS.has(name)) {
      const value = eq === -1 ? argv[++i] : arg.slice(eq + 1);
      if (value === undefined || value === '') throw new ConfigError(`${name} needs a value. Run pulsecommit-mcp --help.`);
      flags.set(name, value);
    } else if (arg === '--help' || arg === '-h' || arg === '--version' || arg === '-v' || arg === '--check') {
      switches.add(arg);
    } else {
      if (!arg.startsWith('-')) throw new ConfigError('Unexpected positional argument. Run pulsecommit-mcp --help.');
      const shown = name.startsWith('--') ? name : name.slice(0, 2);
      throw new ConfigError(`Unknown option ${JSON.stringify(shown)}. Run pulsecommit-mcp --help.`);
    }
  }
  if (switches.has('--help') || switches.has('-h')) return { mode: 'help' };
  if (switches.has('--version') || switches.has('-v')) return { mode: 'version' };

  const path = flags.get('--path') ?? nonEmpty(env.PULSECOMMIT_PATH);
  const githubRepo = flags.get('--github-repo') ?? nonEmpty(env.PULSECOMMIT_GITHUB_REPO);
  if (path && githubRepo) {
    throw new ConfigError('Both PULSECOMMIT_PATH and PULSECOMMIT_GITHUB_REPO are set. Set only one of them.');
  }
  if (!path && !githubRepo) {
    throw new ConfigError('No export source. Set PULSECOMMIT_PATH=/path/to/your/health-export-clone or PULSECOMMIT_GITHUB_REPO=owner/repo.');
  }
  let github: GitHubConfig | undefined;
  if (githubRepo) {
    if (!isValidGitHubRepo(githubRepo)) {
      throw new ConfigError(`PULSECOMMIT_GITHUB_REPO must look like owner/repo, got ${JSON.stringify(githubRepo)}.`);
    }
    const token = nonEmpty(env.PULSECOMMIT_GITHUB_TOKEN)?.trim();
    if (!token) {
      throw new ConfigError('PULSECOMMIT_GITHUB_TOKEN is empty. Set it to a fine-grained token with Contents: Read-only on that repository.');
    }
    const ref = flags.get('--github-ref') ?? nonEmpty(env.PULSECOMMIT_GITHUB_REF);
    if (ref !== undefined && !isValidGitHubRef(ref)) {
      throw new ConfigError(`PULSECOMMIT_GITHUB_REF must be a branch or tag name, got ${JSON.stringify(ref)}.`);
    }
    github = { repo: githubRepo, token, ref };
  }

  const rawMax = nonEmpty(env.PULSECOMMIT_MAX_RESULT_CHARS);
  let maxResultChars = DEFAULT_MAX_RESULT_CHARS;
  if (rawMax !== undefined) {
    if (!/^\d+$/.test(rawMax) || Number(rawMax) < 1000) {
      throw new ConfigError(`PULSECOMMIT_MAX_RESULT_CHARS must be a whole number of at least 1000, got ${JSON.stringify(rawMax)}.`);
    }
    maxResultChars = Number(rawMax);
  }

  return {
    mode: switches.has('--check') ? 'check' : 'serve',
    ...(path ? { path } : {}),
    ...(github ? { github } : {}),
    subdir: flags.get('--subdir') ?? nonEmpty(env.PULSECOMMIT_SUBDIR),
    maxResultChars,
  };
}

function nonEmpty(value: string | undefined): string | undefined {
  return value === undefined || value.trim() === '' ? undefined : value;
}
