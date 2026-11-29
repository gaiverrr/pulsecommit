export const DEFAULT_MAX_RESULT_CHARS = 40_000;

export interface ServeConfig {
  mode: 'serve' | 'check';
  path: string;
  subdir?: string;
  maxResultChars: number;
}

export type Config = { mode: 'help' } | { mode: 'version' } | ServeConfig;

export class ConfigError extends Error {}

const VALUE_FLAGS = new Set(['--path', '--subdir', '--github-repo', '--github-ref']);

export const HELP_TEXT = `pulsecommit-mcp - read-only MCP server for a Pulse Commit Apple Health export (stdio).

Usage:
  pulsecommit-mcp [--path <folder>] [--subdir <folder>]
  pulsecommit-mcp --check      load the export, print the first and last day to stderr, exit
  pulsecommit-mcp --version
  pulsecommit-mcp --help

Environment:
  PULSECOMMIT_PATH               export folder (a clone of the export repository); same as --path
  PULSECOMMIT_SUBDIR             folder inside it that holds the YYYY-MM-DD folders; default: auto-detect
  PULSECOMMIT_MAX_RESULT_CHARS   largest tool result in characters; default ${DEFAULT_MAX_RESULT_CHARS}

The server reads files only. It never runs git and makes no network requests.
`;

export function parseConfig(argv: string[], env: NodeJS.ProcessEnv): Config {
  const flags = new Map<string, string>();
  const switches = new Set<string>();
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i] as string;
    const eq = arg.indexOf('=');
    const name = eq === -1 ? arg : arg.slice(0, eq);
    if (VALUE_FLAGS.has(name)) {
      const value = eq === -1 ? argv[++i] : arg.slice(eq + 1);
      if (value === undefined || value === '') throw new ConfigError(`${name} needs a value. Run pulsecommit-mcp --help.`);
      flags.set(name, value);
    } else if (arg === '--help' || arg === '-h' || arg === '--version' || arg === '-v' || arg === '--check') {
      switches.add(arg);
    } else {
      throw new ConfigError(`Unknown argument ${JSON.stringify(arg)}. Run pulsecommit-mcp --help.`);
    }
  }
  if (switches.has('--help') || switches.has('-h')) return { mode: 'help' };
  if (switches.has('--version') || switches.has('-v')) return { mode: 'version' };

  const path = flags.get('--path') ?? nonEmpty(env.PULSECOMMIT_PATH);
  const githubRepo = flags.get('--github-repo') ?? nonEmpty(env.PULSECOMMIT_GITHUB_REPO);
  if (path && githubRepo) {
    throw new ConfigError('Both PULSECOMMIT_PATH and PULSECOMMIT_GITHUB_REPO are set. Set only PULSECOMMIT_PATH.');
  }
  if (githubRepo) {
    throw new ConfigError('The GitHub source is not available in this version. Set PULSECOMMIT_PATH to a local clone instead.');
  }
  if (!path) {
    throw new ConfigError('No export source. Set PULSECOMMIT_PATH=/path/to/your/health-export-clone.');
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
    path,
    subdir: flags.get('--subdir') ?? nonEmpty(env.PULSECOMMIT_SUBDIR),
    maxResultChars,
  };
}

function nonEmpty(value: string | undefined): string | undefined {
  return value === undefined || value.trim() === '' ? undefined : value;
}
