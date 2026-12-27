import { ToolError } from './errors.js';
import { CATALOG } from './schema/catalog.js';
import { checkSchemaVersion, newerMinorWarning, SUPPORTED_SCHEMA } from './schema/version.js';
import type { ExportSource } from './sources/source.js';
import { SourceError } from './sources/source.js';
import { isCalendarDate, isDateString, isKnownTimeZone, localDayEndUtcMs, parseInstant } from './time.js';

export interface Summary {
  date: string;
  timezone: string;
  generated_at?: string;
  latest_sample_at?: string;
  device?: string;
  app_version?: string;
  unavailable_categories: string[];
  metrics: Record<string, Record<string, unknown>>;
  workouts: Record<string, unknown>[];
  state_of_mind: Record<string, unknown>[];
  source_totals: Record<string, Record<string, unknown>>;
}

export interface DayNotice {
  kind: 'newer_schema' | 'unknown_timezone' | 'bad_timestamps';
  text: string;
  value: string;
  count: number;
}

export type DayLoad =
  | { status: 'ok'; date: string; summary: Summary; version: string; partial: boolean; warnings: string[]; notices: DayNotice[] }
  | { status: 'unsupported'; date: string; version: string }
  | { status: 'invalid'; date: string; path: string; reason: string }
  | { status: 'missing'; date: string };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function recordArray(value: unknown): Record<string, unknown>[] | undefined {
  if (value === undefined) return [];
  if (!Array.isArray(value)) return undefined;
  return value.filter(isRecord);
}

function optionalString(value: unknown): string | undefined {
  return typeof value === 'string' ? value : undefined;
}

export async function loadDay(source: ExportSource, date: string): Promise<DayLoad> {
  const file = `${date}/summary.json`;
  const read = await source.readJson(date, 'summary.json');
  if (read.kind === 'missing') return { status: 'missing', date };
  if (read.kind === 'invalid') return { status: 'invalid', date, path: file, reason: read.reason };
  const raw = read.value;
  if (!isRecord(raw)) return { status: 'invalid', date, path: file, reason: 'not a JSON object' };
  const version = checkSchemaVersion(raw.schema_version);
  if (version.status === 'invalid') return { status: 'invalid', date, path: file, reason: version.reason };
  if (version.status === 'unsupported') return { status: 'unsupported', date, version: version.version };
  if (raw.date !== date) {
    return { status: 'invalid', date, path: file, reason: `its date field ${JSON.stringify(raw.date ?? null)} does not match the folder name` };
  }

  const metrics = raw.metrics === undefined ? {} : raw.metrics;
  const workouts = recordArray(raw.workouts);
  const stateOfMind = recordArray(raw.state_of_mind);
  const unavailable = raw.unavailable_categories === undefined ? [] : raw.unavailable_categories;
  if (!isRecord(metrics) || !workouts || !stateOfMind || !Array.isArray(unavailable)) {
    return { status: 'invalid', date, path: file, reason: 'metrics, workouts, state_of_mind or unavailable_categories has the wrong type' };
  }
  const notices: DayNotice[] = [];
  if (version.newerMinor) notices.push({ kind: 'newer_schema', text: newerMinorWarning(date, version.version), value: version.version, count: 1 });
  let timezone = optionalString(raw.timezone) ?? 'UTC';
  if (!isKnownTimeZone(timezone)) {
    const shown = JSON.stringify(timezone);
    notices.push({ kind: 'unknown_timezone', text: `${date}: unknown timezone ${shown}; times are shown in UTC.`, value: shown, count: 1 });
    timezone = 'UTC';
  }
  const metricEntries: Record<string, Record<string, unknown>> = {};
  for (const [category, value] of Object.entries(metrics)) {
    if (isRecord(value)) metricEntries[category] = value;
  }
  const sourceTotals: Record<string, Record<string, unknown>> = {};
  if (isRecord(raw.source_totals)) {
    for (const [category, value] of Object.entries(raw.source_totals)) {
      if (isRecord(value)) sourceTotals[category] = value;
    }
  }
  const summary: Summary = {
    date,
    timezone,
    generated_at: optionalString(raw.generated_at),
    latest_sample_at: optionalString(raw.latest_sample_at),
    device: optionalString(raw.device),
    app_version: optionalString(raw.app_version),
    unavailable_categories: unavailable.filter((c): c is string => typeof c === 'string'),
    metrics: metricEntries,
    workouts,
    state_of_mind: stateOfMind,
    source_totals: sourceTotals,
  };
  const badTimes = invalidTimestamps(summary);
  if (badTimes > 0) {
    const text = `${date}: summary.json has ${badTimes === 1 ? '1 timestamp that is' : `${badTimes} timestamps that are`} not ISO 8601; shown as null.`;
    notices.push({ kind: 'bad_timestamps', text, value: date, count: badTimes });
  }
  const generated = parseInstant(summary.generated_at);
  const partial = generated !== undefined && generated < localDayEndUtcMs(date, timezone);
  return { status: 'ok', date, summary, version: version.version, partial, warnings: notices.map((n) => n.text), notices };
}

function invalidTimestamps(summary: Summary): number {
  const values: unknown[] = [summary.generated_at, summary.latest_sample_at];
  for (const w of summary.workouts) {
    values.push(w.start_date, w.end_date);
    if (Array.isArray(w.recorded_intervals)) {
      for (const i of w.recorded_intervals) if (isRecord(i)) values.push(i.start_date, i.end_date);
    }
  }
  for (const entry of summary.state_of_mind) values.push(entry.time);
  for (const [category, metrics] of Object.entries(summary.metrics)) {
    for (const [key, spec] of Object.entries(CATALOG[category]?.keys ?? {})) {
      if (spec.type === 'timestamp') values.push(metrics[key]);
    }
  }
  return values.filter((v) => v !== undefined && v !== null && parseInstant(v) === undefined).length;
}

export const LOAD_CONCURRENCY = 6;

export async function loadDays(source: ExportSource, dates: string[], concurrency = LOAD_CONCURRENCY): Promise<DayLoad[]> {
  const results: DayLoad[] = new Array(dates.length);
  let next = 0;
  let failure: { error: unknown } | undefined;
  const worker = async (): Promise<void> => {
    while (!failure && next < dates.length) {
      const index = next++;
      try {
        results[index] = await loadDay(source, dates[index] as string);
      } catch (error) {
        failure ??= { error };
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(Math.max(1, concurrency), dates.length) }, worker));
  if (failure) throw failure.error;
  return results;
}

export async function loadDayMap(source: ExportSource, dates: string[]): Promise<Map<string, DayLoad>> {
  const loads = await loadDays(source, dates);
  return new Map(dates.map((date, i) => [date, loads[i] as DayLoad]));
}

export async function listDays(source: ExportSource): Promise<string[]> {
  try {
    return await source.listDays();
  } catch (error) {
    throw asToolError(error);
  }
}

export function asToolError(error: unknown): unknown {
  if (error instanceof SourceError) return new ToolError('source_unreachable', error.message, error.hint);
  return error;
}

export function parseDateArgument(value: string, days: string[], name = 'date'): string {
  if (value === 'latest') {
    const latest = days[days.length - 1];
    if (!latest) throw new ToolError('day_not_found', 'The export has no days yet.', 'Run an export from the app, then pull the repository.');
    return latest;
  }
  if (!isDateString(value) || !isCalendarDate(value)) {
    throw new ToolError(
      'invalid_date',
      `${name} ${JSON.stringify(value)} is not a calendar date.`,
      'Use YYYY-MM-DD, for example 2026-05-14, or "latest".',
    );
  }
  return value;
}

export function nearestDays(date: string, days: string[]): string {
  const earlier = [...days].reverse().find((d) => d < date);
  const later = days.find((d) => d > date);
  const parts = [earlier, later].filter((d): d is string => d !== undefined);
  return parts.length > 0 ? `Nearest exported days: ${parts.join(', ')}.` : 'The export has no days.';
}

export function dayLoadError(load: Exclude<DayLoad, { status: 'ok' }>, days: string[], serverVersion: string): ToolError {
  switch (load.status) {
    case 'missing':
      return new ToolError('day_not_found', `No export for ${load.date}.`, nearestDays(load.date, days));
    case 'unsupported':
      return new ToolError(
        'schema_major_unsupported',
        `${load.date} uses export schema ${load.version}; this server reads ${SUPPORTED_SCHEMA}.`,
        `pulsecommit-mcp ${serverVersion} supports schema ${SUPPORTED_SCHEMA}. Update the server to read schema ${load.version}.`,
      );
    case 'invalid':
      return new ToolError('invalid_export_file', `${load.path} cannot be read: ${load.reason}.`, `Re-export ${load.date} from the app or restore ${load.path}.`);
  }
}
