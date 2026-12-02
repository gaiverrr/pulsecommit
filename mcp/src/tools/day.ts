import { ToolError } from '../errors.js';
import { dayLoadError, listDays, loadDay, parseDateArgument, type Summary } from '../export.js';
import { metricInfo, WORKOUT_COLUMNS } from '../schema/catalog.js';
import { formatLocal } from '../time.js';
import { withFileTimes } from '../workoutTimes.js';
import type { ToolContext } from './context.js';

export const DAY_DESCRIPTION =
  'One exported day: every summary metric with its unit, workouts as a compact table, State of Mind entries, unavailable categories and the sample files that exist. date is YYYY-MM-DD or "latest". format "markdown" returns the summary.md text the app wrote.';

export interface DayArgs {
  date: string;
  format: 'json' | 'markdown';
}

function numberOrNull(value: unknown): number | null {
  return typeof value === 'number' ? value : null;
}

function metricsView(summary: Summary, notes: string[]): Record<string, Record<string, { value: unknown; unit: string | null }>> {
  const out: Record<string, Record<string, { value: unknown; unit: string | null }>> = {};
  for (const [category, values] of Object.entries(summary.metrics)) {
    const entry: Record<string, { value: unknown; unit: string | null }> = {};
    for (const [key, value] of Object.entries(values)) {
      if (key === 'unit') continue;
      const info = metricInfo(category, key, values.unit, value);
      const shown = info.type === 'timestamp' ? formatLocal(value, summary.timezone) : value;
      entry[key] = { value: shown, unit: info.unit };
      if (!info.known && info.type === 'number' && info.unit === null) {
        notes.push(`${category}.${key} has no known unit.`);
      } else if (!info.known) {
        notes.push(`${category}.${key} is not in this server's catalog; it is shown as exported.`);
      }
    }
    out[category] = entry;
  }
  return out;
}

function workoutRows(summary: Summary, workouts: Record<string, unknown>[]): unknown[][] {
  return workouts.map((w) => [
    typeof w.id === 'string' ? w.id : null,
    typeof w.type === 'string' ? w.type : null,
    formatLocal(w.start_date, summary.timezone),
    numberOrNull(w.duration_minutes),
    numberOrNull(w.distance_km),
    numberOrNull(w.active_energy_kcal),
    numberOrNull(w.avg_hr),
    numberOrNull(w.max_hr),
    typeof w.has_route === 'boolean' ? w.has_route : null,
  ]);
}

export async function getDay(ctx: ToolContext, args: DayArgs): Promise<unknown> {
  const days = await listDays(ctx.source);
  const date = parseDateArgument(args.date, days);
  const load = await loadDay(ctx.source, date);
  if (load.status !== 'ok') throw dayLoadError(load, days, ctx.serverVersion);
  const { summary } = load;

  if (args.format === 'markdown') {
    const markdown = await ctx.source.readText(date, 'summary.md');
    if (markdown === undefined) {
      throw new ToolError('invalid_export_file', `${date}/summary.md is missing or unreadable.`, 'Use format "json", or re-export the day from the app.');
    }
    return { date, timezone: summary.timezone, partial: load.partial, format: 'markdown', markdown, warnings: load.warnings };
  }

  const notes: string[] = [];
  const fileTimes = await Promise.all(summary.workouts.map((w) => withFileTimes(ctx.source, date, w)));
  const warnings = [...load.warnings, ...fileTimes.flatMap((t) => (t.warning ? [t.warning] : []))];
  if (fileTimes.some((t) => t.file)) notes.push('summary.json has no start time for some workouts; their start comes from workouts/*.json.');
  const unavailable = new Set(summary.unavailable_categories);
  const sampleFiles = (await ctx.source.listSampleCategories(date)).filter((c) => c !== 'workouts' && !unavailable.has(c));
  if (load.partial) notes.push('This day was exported before it ended; totals cover the day up to generated_at.');

  return {
    date,
    timezone: summary.timezone,
    partial: load.partial,
    schema_version: load.version,
    generated_at: formatLocal(summary.generated_at, summary.timezone),
    latest_sample_at: formatLocal(summary.latest_sample_at, summary.timezone),
    device: summary.device ?? null,
    metrics: metricsView(summary, notes),
    workouts: { columns: WORKOUT_COLUMNS.columns, units: WORKOUT_COLUMNS.units, rows: workoutRows(summary, fileTimes.map((t) => t.workout)) },
    state_of_mind: summary.state_of_mind.map((entry) => ({
      time: formatLocal(entry.time, summary.timezone),
      valence: numberOrNull(entry.valence),
      unit: 'valence',
      labels: Array.isArray(entry.labels) ? entry.labels.filter((l) => typeof l === 'string') : [],
    })),
    unavailable_categories: summary.unavailable_categories,
    sample_files: sampleFiles,
    notes,
    warnings,
  };
}
