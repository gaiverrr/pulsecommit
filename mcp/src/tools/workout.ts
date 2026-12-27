import { ToolError } from '../errors.js';
import { type DayLoad, listDays, loadDays, parseDateArgument, type Summary } from '../export.js';
import { formatLocal } from '../time.js';
import { withFileTimes } from '../workoutTimes.js';
import type { ToolContext } from './context.js';
import { compareText, numberOrNull, stringOrNull } from './listWorkouts.js';

export const WORKOUT_DESCRIPTION =
  'One workout in detail from the daily summary (start and end from workouts/*.json when an older summary lacks them): source, duration, elapsed and moving time, distance, pace, speed, energy, heart rate, effort, 1-min HR recovery, zones and laps or segments, with units. id is the full id from list_workouts or get_day, or a unique prefix of 8 or more characters. Route coordinates are not returned.';

export const MAX_INTERVAL_ROWS = 100;
const MIN_PREFIX = 8;
const ID_PATTERN = /^[A-Za-z0-9-]+$/;
const FORWARD_HOLD = 'custom_thresholds_forward_hold_max_30s';

export interface WorkoutArgs {
  id: string;
  date?: string;
  include_intervals: boolean;
}

interface Match {
  date: string;
  summary: Summary;
  partial: boolean;
  warnings: string[];
  workout: Record<string, unknown>;
}

function measure(value: unknown, unit: string): { value: number; unit: string } | null {
  const n = numberOrNull(value);
  return n === null ? null : { value: n, unit };
}

function zones(raw: unknown): Record<string, unknown> | null {
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) return null;
  const z = raw as Record<string, unknown>;
  const bounds = Array.isArray(z.lower_bounds_bpm) ? z.lower_bounds_bpm.map(numberOrNull) : [];
  const seconds = Array.isArray(z.seconds_by_zone) ? z.seconds_by_zone.map(numberOrNull) : [];
  const method = stringOrNull(z.method);
  const aligned = seconds.length === bounds.length + 1;
  const notes: string[] = [];
  if (method === FORWARD_HOLD) {
    notes.push('Zones use the thresholds set in the app. Seconds are estimated from heart-rate readings, each held for at most 30 s.');
  } else {
    notes.push('Seconds per zone are estimates; see method.');
  }
  if (!aligned) notes.push('The zone bounds and durations do not line up; from_bpm and to_bpm are null.');
  return {
    columns: ['zone', 'from_bpm', 'to_bpm', 'seconds'],
    units: [null, 'bpm', 'bpm', 's'],
    rows: seconds.map((s, i) => [
      i + 1,
      aligned && i > 0 ? bounds[i - 1] : null,
      aligned && i < bounds.length ? bounds[i] : null,
      s,
    ]),
    active_seconds: measure(z.active_seconds, 's'),
    method,
    notes,
  };
}

function intervals(raw: unknown, timeZone: string): Record<string, unknown> | null {
  if (!Array.isArray(raw)) return null;
  const all = raw.filter((i): i is Record<string, unknown> => typeof i === 'object' && i !== null && !Array.isArray(i));
  const page = all.slice(0, MAX_INTERVAL_ROWS);
  return {
    columns: ['kind', 'start', 'end', 'duration_s'],
    units: [null, null, null, 's'],
    rows: page.map((i) => [stringOrNull(i.kind), formatLocal(i.start_date, timeZone), formatLocal(i.end_date, timeZone), numberOrNull(i.duration_seconds)]),
    total: all.length,
    returned: page.length,
    truncated: page.length < all.length,
    next_offset: null,
  };
}

function matchesIn(load: DayLoad, prefix: string): Match[] {
  if (load.status !== 'ok') return [];
  return load.summary.workouts
    .filter((w) => typeof w.id === 'string' && w.id.toUpperCase().startsWith(prefix))
    .map((workout) => ({ date: load.date, summary: load.summary, partial: load.partial, warnings: load.warnings, workout }));
}

async function find(ctx: ToolContext, prefix: string, dates: string[]): Promise<Match[]> {
  const matches: Match[] = [];
  for (const load of await loadDays(ctx.source, dates)) matches.push(...matchesIn(load, prefix));
  return matches;
}

function candidates(matches: Match[]): string {
  const listed = matches
    .slice(0, 10)
    .map((m) => `${m.date} ${String(m.workout.id)} ${stringOrNull(m.workout.type) ?? 'unknown'}`)
    .join('; ');
  const more = matches.length > 10 ? ` and ${matches.length - 10} more` : '';
  return `Matching workouts: ${listed}${more}. Pass a longer prefix or the full id.`;
}

export async function getWorkout(ctx: ToolContext, args: WorkoutArgs): Promise<unknown> {
  if (!ID_PATTERN.test(args.id) || args.id.length < MIN_PREFIX) {
    throw new ToolError(
      'workout_not_found',
      `${JSON.stringify(args.id)} is not a workout id or a prefix of ${MIN_PREFIX} or more characters.`,
      'Use an id from list_workouts or get_day: letters, digits and hyphens, at least 8 characters.',
    );
  }
  const days = await listDays(ctx.source);
  const prefix = args.id.toUpperCase();
  const notes: string[] = [];
  let matches: Match[] = [];
  if (args.date !== undefined) {
    const date = parseDateArgument(args.date, days);
    if (days.includes(date)) matches = await find(ctx, prefix, [date]);
    if (matches.length === 0) notes.push(`No workout with this id on ${date}; all days were searched.`);
  }
  if (matches.length === 0) matches = await find(ctx, prefix, days);
  matches.sort((a, b) => compareText(a.date, b.date) || compareText(String(a.workout.id), String(b.workout.id)));

  if (matches.length === 0) {
    throw new ToolError('workout_not_found', `No exported workout has an id starting with ${args.id}.`, 'list_workouts lists workouts with their full ids.');
  }
  const exact = matches.filter((m) => String(m.workout.id).toUpperCase() === prefix);
  if (exact.length > 1) {
    throw new ToolError(
      'workout_not_found',
      `The id ${String(exact[0]?.workout.id)} is in ${exact.length} day folders: ${exact.map((m) => m.date).join(', ')}.`,
      `Pass date to pick one, for example date: "${exact[0]?.date}".`,
    );
  }
  if (matches.length > 1 && exact.length !== 1) {
    throw new ToolError('workout_not_found', `${matches.length} workouts match ${args.id}.`, candidates(matches));
  }
  const match = (exact[0] ?? matches[0]) as Match;
  const { summary } = match;
  const tz = summary.timezone;
  const fileTimes = await withFileTimes(ctx.source, match.date, match.workout);
  const w = fileTimes.workout;
  const warnings = fileTimes.warning ? [...match.warnings, fileTimes.warning] : match.warnings;
  if (fileTimes.file && fileTimes.filled) {
    notes.push(`summary.json has no start time for this workout; ${fileTimes.filled.join(', ')} ${fileTimes.filled.length === 1 ? 'comes' : 'come'} from ${fileTimes.file}.`);
  }
  const hasRoute = typeof w.has_route === 'boolean' ? w.has_route : null;
  if (hasRoute) notes.push('This workout has a route; route coordinates are not available from this server.');
  if (match.partial) notes.push('This day was exported before it ended.');
  if (w.heart_rate_method === 'samples_in_window') {
    notes.push('Heart rate comes from readings recorded during the workout window, not from workout statistics; max can understate the peak when readings are minutes apart.');
  }
  const intervalCount = Array.isArray(w.recorded_intervals) ? w.recorded_intervals.length : 0;
  if (args.include_intervals && intervalCount > MAX_INTERVAL_ROWS) {
    notes.push(`Only the first ${MAX_INTERVAL_ROWS} of ${intervalCount} laps and segments are returned; ${intervalCount - MAX_INTERVAL_ROWS} are omitted.`);
  }
  if (args.include_intervals && !Array.isArray(w.recorded_intervals)) notes.push('No laps or segments were recorded for this workout.');

  return {
    date: match.date,
    timezone: tz,
    partial: match.partial,
    id: stringOrNull(w.id),
    type: stringOrNull(w.type),
    start: formatLocal(w.start_date, tz),
    end: formatLocal(w.end_date, tz),
    duration: measure(w.duration_seconds, 's') ?? measure(w.duration_minutes, 'min'),
    distance: measure(w.distance_meters, 'm') ?? measure(w.distance_km, 'km'),
    average_pace: measure(w.average_pace_seconds_per_km, 's/km'),
    average_speed: measure(w.average_speed_kph, 'km/h'),
    active_energy: measure(w.active_energy_kcal, 'kcal'),
    source: w.source_name === undefined && w.source_bundle_id === undefined
      ? null
      : { name: stringOrNull(w.source_name), bundle_id: stringOrNull(w.source_bundle_id) },
    elapsed: measure(w.elapsed_seconds, 's'),
    moving: w.moving_seconds === undefined ? null : { value: numberOrNull(w.moving_seconds), unit: 's', method: stringOrNull(w.moving_time_method) },
    heart_rate: {
      avg: numberOrNull(w.avg_hr),
      max: numberOrNull(w.max_hr),
      unit: 'bpm',
      method: stringOrNull(w.heart_rate_method),
      sample_count: numberOrNull(w.heart_rate_sample_count),
    },
    effort: w.effort_score === undefined ? null : { score: numberOrNull(w.effort_score), kind: stringOrNull(w.effort_score_kind) },
    heart_rate_recovery_one_minute_bpm: numberOrNull(w.heart_rate_recovery_one_minute_bpm),
    heart_rate_zones: zones(w.heart_rate_zones),
    intervals: args.include_intervals ? intervals(w.recorded_intervals, tz) : null,
    has_route: hasRoute,
    notes,
    warnings,
  };
}
