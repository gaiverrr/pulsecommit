import { ToolError } from '../errors.js';
import { type DayLoad, listDays, loadDayMap, type Summary } from '../export.js';
import { RANGES_TRUNCATED_NOTE, RangeWarnings, rangeLists, round } from '../output.js';
import { movingMinutes, WORKOUT_TYPES } from '../schema/catalog.js';
import { daysInclusive, eachDate, formatLocal, parseInstant } from '../time.js';
import { withFileTimes } from '../workoutTimes.js';
import type { ToolContext } from './context.js';
import { MAX_RANGE_DAYS, resolveRange } from './dailyMetrics.js';

export const LIST_WORKOUTS_DESCRIPTION =
  'Workouts in a date range from the daily summaries, newest first, as one table with units, plus totals by type for the whole range. Filter by type (e.g. outdoor_run). Paged with limit and offset. Full ids for get_workout.';

const TYPE_PATTERN = /^[a-z0-9_]+$/;

export interface ListWorkoutsArgs {
  start_date?: string;
  end_date?: string;
  days?: number;
  type?: string;
  limit: number;
  offset: number;
}

export function numberOrNull(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null;
}

export function stringOrNull(value: unknown): string | null {
  return typeof value === 'string' ? value : null;
}

interface Found {
  date: string;
  summary: Summary;
  workout: Record<string, unknown>;
  startMs: number;
}

const COLUMNS = ['date', 'id', 'type', 'start', 'duration_min', 'distance_km', 'active_energy_kcal', 'avg_hr', 'max_hr', 'pace_s_per_km', 'speed_kph', 'has_route', 'source_name', 'moving_min'];
const UNITS = [null, null, null, null, 'min', 'km', 'kcal', 'bpm', 'bpm', 's/km', 'km/h', null, null, 'min'];

function row(found: Found): unknown[] {
  const w = found.workout;
  return [
    found.date,
    stringOrNull(w.id),
    stringOrNull(w.type),
    formatLocal(w.start_date, found.summary.timezone),
    numberOrNull(w.duration_minutes),
    numberOrNull(w.distance_km),
    numberOrNull(w.active_energy_kcal),
    numberOrNull(w.avg_hr),
    numberOrNull(w.max_hr),
    numberOrNull(w.average_pace_seconds_per_km),
    numberOrNull(w.average_speed_kph),
    typeof w.has_route === 'boolean' ? w.has_route : null,
    stringOrNull(w.source_name),
    movingMinutes(w.moving_seconds),
  ];
}

async function typesPresent(ctx: ToolContext, days: string[]): Promise<string[]> {
  const types = new Set<string>();
  const loads = await loadDayMap(ctx.source, days);
  for (const date of days) {
    const load = loads.get(date) as DayLoad;
    if (load.status !== 'ok') continue;
    for (const w of load.summary.workouts) if (typeof w.type === 'string') types.add(w.type);
  }
  return [...types].sort();
}

export function compareText(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

function compareFound(a: Found, b: Found): number {
  return compareText(b.date, a.date) || b.startMs - a.startMs || compareText(String(a.workout.id), String(b.workout.id));
}

async function fillPageStarts(ctx: ToolContext, found: Found[], offset: number, limit: number): Promise<string[]> {
  const pageDates = new Set(found.slice(offset, offset + limit).map((f) => f.date));
  const targets = found.filter((f) => pageDates.has(f.date));
  const results = await Promise.all(targets.map((f) => withFileTimes(ctx.source, f.date, f.workout)));
  const warnings: string[] = [];
  targets.forEach((f, i) => {
    const result = results[i];
    if (!result) return;
    f.workout = result.workout;
    f.startMs = parseInstant(result.workout.start_date) ?? 0;
    if (result.warning) warnings.push(result.warning);
  });
  found.sort(compareFound);
  return warnings;
}

function sumOrNull(values: (number | null)[]): number | null {
  const present = values.filter((v): v is number => v !== null);
  return present.length > 0 ? round(present.reduce((a, b) => a + b, 0)) : null;
}

export async function listWorkouts(ctx: ToolContext, args: ListWorkoutsArgs): Promise<unknown> {
  const days = await listDays(ctx.source);
  const notes: string[] = [];
  const { start, end } = resolveRange(args, days, notes);
  const span = daysInclusive(start, end);
  if (span > MAX_RANGE_DAYS) {
    throw new ToolError('range_too_large', `${span} days is more than the ${MAX_RANGE_DAYS}-day limit.`, `Use a range of ${MAX_RANGE_DAYS} days or fewer.`);
  }
  if (args.type !== undefined && (!TYPE_PATTERN.test(args.type) || !WORKOUT_TYPES.includes(args.type))) {
    const present = await typesPresent(ctx, days);
    if (!TYPE_PATTERN.test(args.type) || !present.includes(args.type)) {
      throw new ToolError(
        'unknown_workout_type',
        `No exported workout has the type ${JSON.stringify(args.type)}.`,
        present.length > 0 ? `Types in this export: ${present.join(', ')}.` : 'This export has no workouts.',
      );
    }
  }

  const exported = new Set(days);
  const found: Found[] = [];
  const partialDays: string[] = [];
  const unsupported: string[] = [];
  const warnings = new RangeWarnings();
  const typesInRange = new Set<string>();
  let daysExported = 0;
  const loads = await loadDayMap(ctx.source, eachDate(start, end).filter((date) => exported.has(date)));
  for (const date of eachDate(start, end)) {
    if (!exported.has(date)) continue;
    daysExported += 1;
    const load = loads.get(date) as DayLoad;
    if (load.status !== 'ok') {
      unsupported.push(date);
      if (load.status === 'invalid') warnings.problem(`${load.path} cannot be read (${load.reason}).`);
      if (load.status === 'unsupported') warnings.unsupportedSchema(load.version);
      if (load.status === 'missing') warnings.problem(`${date}/summary.json disappeared while it was being read.`);
      continue;
    }
    warnings.day(load.notices);
    if (load.partial) partialDays.push(date);
    for (const workout of load.summary.workouts) {
      if (typeof workout.type === 'string') typesInRange.add(workout.type);
      if (args.type !== undefined && workout.type !== args.type) continue;
      found.push({ date, summary: load.summary, workout, startMs: parseInstant(workout.start_date) ?? 0 });
    }
  }
  found.sort(compareFound);
  for (const problem of await fillPageStarts(ctx, found, args.offset, args.limit)) warnings.problem(problem);

  const page = found.slice(args.offset, args.offset + args.limit);
  const nextOffset = args.offset + page.length < found.length ? args.offset + page.length : null;

  const byType = new Map<string, Found[]>();
  for (const f of found) {
    const type = stringOrNull(f.workout.type) ?? 'unknown';
    byType.set(type, [...(byType.get(type) ?? []), f]);
  }
  const totalsRows = [...byType.entries()]
    .sort(([a], [b]) => compareText(a, b))
    .map(([type, list]) => [
      type,
      list.length,
      sumOrNull(list.map((f) => numberOrNull(f.workout.duration_minutes))),
      sumOrNull(list.map((f) => numberOrNull(f.workout.distance_km))),
      sumOrNull(list.map((f) => numberOrNull(f.workout.active_energy_kcal))),
    ]);

  if (args.type !== undefined && found.length === 0) {
    const inRange = [...typesInRange].sort();
    notes.push(
      inRange.length > 0
        ? `No ${args.type} workouts from ${start} to ${end}. Types in this range: ${inRange.join(', ')}.`
        : `No ${args.type} workouts from ${start} to ${end}, and no workouts of any type in this range.`,
    );
  }
  if (partialDays.length > 0) notes.push('Partial days were exported before they ended; a workout after generated_at is not in them yet.');
  if (found.some((f) => f.workout.has_route === true)) notes.push('Route coordinates are not available from this server.');
  const lists = rangeLists({ partial_days: partialDays, unsupported_schema: unsupported });
  if (lists.truncated) notes.push(RANGES_TRUNCATED_NOTE);

  return {
    range: { start, end, days: span },
    type: args.type ?? null,
    columns: COLUMNS,
    units: UNITS,
    rows: page.map(row),
    total: found.length,
    returned: page.length,
    truncated: nextOffset !== null,
    next_offset: nextOffset,
    totals_by_type: {
      columns: ['type', 'count', 'duration_min', 'distance_km', 'active_energy_kcal'],
      units: [null, 'workouts', 'min', 'km', 'kcal'],
      rows: totalsRows,
    },
    coverage: {
      days_expected: span,
      days_exported: daysExported,
      days_partial: partialDays.length,
      days_unsupported: unsupported.length,
      partial_days: lists.ranges.partial_days,
      unsupported_schema: lists.ranges.unsupported_schema,
      ...(lists.truncated ? { ranges_truncated: true } : {}),
    },
    notes,
    warnings: warnings.list(),
  };
}
