import { type CallToolResult, McpServer } from '@modelcontextprotocol/server';
import * as z from 'zod';
import { ToolError } from './errors.js';
import { asToolError } from './export.js';
import { budgetedResult, errorResult } from './output.js';
import { SCHEMA_URI, schemaMarkdown } from './schema/resource.js';
import type { ExportSource } from './sources/source.js';
import { READ_ONLY_ANNOTATIONS, type ToolContext } from './tools/context.js';
import { DAILY_METRICS_DESCRIPTION, dailyMetricsTooLargeFix, getDailyMetrics, MAX_RANGE_DAYS } from './tools/dailyMetrics.js';
import { DAY_DESCRIPTION, getDay } from './tools/day.js';
import { LIST_WORKOUTS_DESCRIPTION, listWorkouts } from './tools/listWorkouts.js';
import { getOverview, OVERVIEW_DESCRIPTION } from './tools/overview.js';
import { getSamples, MAX_SAMPLE_DAYS, SAMPLES_DESCRIPTION } from './tools/samples.js';
import { getWorkout, WORKOUT_DESCRIPTION } from './tools/workout.js';

export const SERVER_NAME = 'pulsecommit';

export const INSTRUCTIONS =
  'Reads the user\'s Pulse Commit Apple Health export, one folder per day. Start with get_overview to see the date span, metric names and units. For anything spanning more than one day use get_daily_metrics, not repeated get_day calls. Report units with every value. A null value is missing data, not zero. Partial days were exported before the day ended. Do not give medical advice.';

export type Logger = (line: string) => void;

export const stderrLogger: Logger = (line) => {
  process.stderr.write(`pulsecommit-mcp: ${line}\n`);
};

export interface OverviewCache {
  get(revision: string): Promise<unknown | undefined>;
  put(revision: string, overview: unknown): Promise<void>;
}

export interface ServerOptions {
  source: ExportSource;
  serverVersion: string;
  maxResultChars: number;
  logger?: Logger;
  instructions?: string;
  sourceNote?: string;
  overviewCache?: OverviewCache;
}

const dateArg = z.string().max(32);

export function createServer(options: ServerOptions): McpServer {
  const logger = options.logger ?? stderrLogger;
  const ctx: ToolContext = {
    source: options.source,
    serverVersion: options.serverVersion,
    maxResultChars: options.maxResultChars,
    sourceNote: options.sourceNote,
  };
  const annotations = { ...READ_ONLY_ANNOTATIONS, openWorldHint: options.source.openWorld };
  const server = new McpServer({ name: SERVER_NAME, version: options.serverVersion }, { instructions: options.instructions ?? INSTRUCTIONS });

  async function run(tool: string, fix: string, handler: () => Promise<unknown>): Promise<CallToolResult> {
    const started = performance.now();
    let result: CallToolResult;
    let outcome = 'ok';
    try {
      result = budgetedResult(await handler(), ctx.maxResultChars, fix);
      if (result.isError) outcome = 'result_too_large';
    } catch (raw) {
      const error = asToolError(raw);
      if (!(error instanceof ToolError)) {
        logger(`tool=${tool} error=internal`);
        throw error;
      }
      outcome = error.code;
      result = errorResult(error);
    }
    logger(`tool=${tool} ms=${Math.round(performance.now() - started)} result=${outcome}`);
    return result;
  }

  async function overview(): Promise<unknown> {
    const cache = options.overviewCache;
    if (!cache || !options.source.revision) return getOverview(ctx);
    const revision = await options.source.revision();
    const cached = await cache.get(revision);
    if (cached !== undefined) return cached;
    const fresh = await getOverview(ctx);
    await cache.put(revision, fresh);
    return fresh;
  }

  server.registerTool(
    'get_overview',
    { description: OVERVIEW_DESCRIPTION, inputSchema: z.strictObject({}), annotations },
    () => run('get_overview', 'Raise PULSECOMMIT_MAX_RESULT_CHARS (default 40000). If it is already at the default, report this as a bug.', overview),
  );

  server.registerTool(
    'get_day',
    {
      description: DAY_DESCRIPTION,
      inputSchema: z.strictObject({
        date: dateArg.default('latest').describe('YYYY-MM-DD, or "latest" for the most recent exported day'),
        format: z.enum(['json', 'markdown']).default('json'),
      }),
      annotations,
    },
    (args) => run('get_day', 'Try the other format, or raise PULSECOMMIT_MAX_RESULT_CHARS.', () => getDay(ctx, args)),
  );

  server.registerTool(
    'get_daily_metrics',
    {
      description: DAILY_METRICS_DESCRIPTION,
      inputSchema: z.strictObject({
        metrics: z
          .array(z.string().max(80))
          .min(1)
          .max(8)
          .describe('category.key names from get_overview, e.g. ["sleep.duration_minutes", "hrv_sdnn.avg"]'),
        start_date: dateArg.optional().describe('YYYY-MM-DD or "latest". Default: end_date minus days + 1'),
        end_date: dateArg.optional().describe('YYYY-MM-DD or "latest". Default: the latest exported day'),
        days: z
          .number()
          .int()
          .min(1)
          .max(MAX_RANGE_DAYS)
          .optional()
          .describe('Range length, default 30. Ignored when start_date and end_date are both given'),
        granularity: z.enum(['day', 'week', 'month']).default('day'),
        exclude_partial: z.boolean().default(false).describe('Leave days exported before they ended out of stats and buckets'),
      }),
      annotations,
    },
    (args) =>
      run('get_daily_metrics', dailyMetricsTooLargeFix(args.granularity), () =>
        getDailyMetrics(ctx, args),
      ),
  );

  server.registerTool(
    'list_workouts',
    {
      description: LIST_WORKOUTS_DESCRIPTION,
      inputSchema: z.strictObject({
        start_date: dateArg.optional().describe('YYYY-MM-DD or "latest". Default: end_date minus days + 1'),
        end_date: dateArg.optional().describe('YYYY-MM-DD or "latest". Default: the latest exported day'),
        days: z.number().int().min(1).max(MAX_RANGE_DAYS).optional().describe('Range length, default 30'),
        type: z.string().max(64).optional().describe('Workout type, e.g. outdoor_run'),
        limit: z.number().int().min(1).max(200).default(50),
        offset: z.number().int().min(0).default(0),
      }),
      annotations,
    },
    (args) => run('list_workouts', 'Use a smaller limit or a shorter range.', () => listWorkouts(ctx, args)),
  );

  server.registerTool(
    'get_workout',
    {
      description: WORKOUT_DESCRIPTION,
      inputSchema: z.strictObject({
        id: z.string().max(64).describe('Full workout id, or a unique prefix of 8+ characters'),
        date: dateArg.optional().describe('Optional YYYY-MM-DD hint for a faster lookup'),
        include_intervals: z.boolean().default(true),
      }),
      annotations,
    },
    (args) => run('get_workout', 'Pass include_intervals: false.', () => getWorkout(ctx, args)),
  );

  server.registerTool(
    'get_samples',
    {
      description: SAMPLES_DESCRIPTION,
      inputSchema: z.strictObject({
        category: z.string().max(64).describe('Sample category from get_overview, e.g. heart_rate, sleep'),
        date: dateArg.describe('YYYY-MM-DD or "latest"'),
        end_date: dateArg.optional().describe(`Optional last day; at most ${MAX_SAMPLE_DAYS} days in total`),
        bucket: z.enum(['raw', '5min', '15min', 'hour']).default('raw'),
        limit: z.number().int().min(1).max(1000).default(200),
        offset: z.number().int().min(0).default(0),
      }),
      annotations,
    },
    (args) => run('get_samples', 'Use a smaller limit, a bucket, or a shorter range.', () => getSamples(ctx, args)),
  );

  server.registerResource(
    'schema',
    SCHEMA_URI,
    { title: 'Pulse Commit export schema', description: 'Layout, metric catalog with units and aggregation, and reading rules.', mimeType: 'text/markdown' },
    async (uri) => ({ contents: [{ uri: uri.href, mimeType: 'text/markdown', text: schemaMarkdown() }] }),
  );

  return server;
}
