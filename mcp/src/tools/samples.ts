import { type BucketSize, bucketStartUtcMs } from '../bucket.js';
import { ToolError } from '../errors.js';
import { dayLoadError, listDays, loadDay, nearestDays, parseDateArgument } from '../export.js';
import { boundedWarnings, RANGES_TRUNCATED_NOTE, rangeLists, round, unsupportedSchemaWarnings } from '../output.js';
import { SAMPLE_CATALOG } from '../schema/catalog.js';
import { checkSchemaVersion, newerMinorWarning } from '../schema/version.js';
import { daysInclusive, eachDate, formatLocal, parseInstant } from '../time.js';
import type { ToolContext } from './context.js';
import { compareText, numberOrNull, stringOrNull } from './listWorkouts.js';

export const SAMPLES_DESCRIPTION =
  'Raw samples for one category on one day, or up to 7 days with end_date, for intraday questions (heart rate through the day, sleep stages). Optional buckets aligned to local time. Paged with limit and offset. Raw samples are per source and not deduplicated; daily totals are in get_day.';

export const MAX_SAMPLE_DAYS = 7;
const CATEGORY_PATTERN = /^[a-z0-9_]+$/;
const SLEEP_STAGES = ['in_bed', 'asleep_unspecified', 'awake', 'core', 'deep', 'rem'];

export interface SamplesArgs {
  category: string;
  date: string;
  end_date?: string;
  bucket: 'raw' | BucketSize;
  limit: number;
  offset: number;
}

interface DayFile {
  date: string;
  timezone: string;
  samples: Record<string, unknown>[];
}

interface Quantity {
  date: string;
  startMs: number;
  endMs: number;
  timezone: string;
  sub: string | null;
  value: number | null;
  unit: string | null;
  source: string | null;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function instant(value: unknown): number {
  return parseInstant(value) ?? Number.NaN;
}

function at(ms: number, timeZone: string): string | null {
  return Number.isFinite(ms) ? formatLocal(new Date(ms).toISOString(), timeZone) : null;
}

function byTime(a: { startMs: number; endMs: number; source: string | null }, b: { startMs: number; endMs: number; source: string | null }): number {
  return a.startMs - b.startMs || a.endMs - b.endMs || compareText(a.source ?? '', b.source ?? '');
}

function page<T>(rows: T[], args: SamplesArgs): { rows: T[]; total: number; returned: number; truncated: boolean; next_offset: number | null } {
  const slice = rows.slice(args.offset, args.offset + args.limit);
  const next = args.offset + slice.length < rows.length ? args.offset + slice.length : null;
  return { rows: slice, total: rows.length, returned: slice.length, truncated: next !== null, next_offset: next };
}

function subId(category: string, categoryId: unknown): string | null {
  if (typeof categoryId !== 'string' || categoryId === category) return null;
  return categoryId.startsWith(`${category}.`) ? categoryId.slice(category.length + 1) : categoryId;
}

function sleepTable(files: DayFile[], args: SamplesArgs) {
  const rows = files
    .flatMap((f) =>
      f.samples.map((s) => ({
        startMs: instant(s.startDate),
        endMs: instant(s.endDate),
        timezone: f.timezone,
        stage: typeof s.value === 'number' ? (SLEEP_STAGES[s.value] ?? `unknown(${s.value})`) : 'unknown',
        source: stringOrNull(s.sourceName),
      })),
    )
    .sort(byTime);
  const paged = page(rows, args);
  return {
    unit: 'min',
    columns: ['start', 'end', 'stage', 'minutes', 'source'],
    units: [null, null, null, 'min', null],
    ...paged,
    rows: paged.rows.map((r) => [
      at(r.startMs, r.timezone),
      at(r.endMs, r.timezone),
      r.stage,
      Number.isFinite(r.endMs - r.startMs) ? round((r.endMs - r.startMs) / 60_000) : null,
      r.source,
    ]),
  };
}

function stateOfMindTable(files: DayFile[], args: SamplesArgs) {
  const rows = files
    .flatMap((f) =>
      f.samples.map((s) => {
        const entry = isRecord(s.entry) ? s.entry : {};
        const at = instant(entry.time);
        return {
          startMs: at,
          endMs: at,
          timezone: f.timezone,
          valence: numberOrNull(entry.valence),
          labels: Array.isArray(entry.labels) ? entry.labels.filter((l): l is string => typeof l === 'string') : [],
          source: stringOrNull(s.sourceName),
        };
      }),
    )
    .sort(byTime);
  const paged = page(rows, args);
  return {
    unit: 'valence',
    columns: ['time', 'valence', 'labels', 'source'],
    units: [null, 'valence', null, null],
    ...paged,
    rows: paged.rows.map((r) => [at(r.startMs, r.timezone), r.valence, r.labels, r.source]),
  };
}

function quantities(category: string, files: DayFile[], notes: string[]): Quantity[] {
  const spec = SAMPLE_CATALOG[category];
  const passedThrough = new Set<string>();
  const rows = files.flatMap((f) =>
    f.samples.map((s) => {
      const sub = subId(category, s.categoryId);
      const exported = stringOrNull(s.unit);
      let unit: string | null = null;
      if (sub !== null && spec?.subUnits?.[sub] !== undefined) unit = spec.subUnits[sub] as string;
      else if (sub === null && spec) unit = spec.unit;
      else {
        unit = exported;
        passedThrough.add(sub === null ? category : `${category}.${sub}`);
      }
      return {
        date: f.date,
        startMs: instant(s.startDate),
        endMs: instant(s.endDate),
        timezone: f.timezone,
        sub,
        value: numberOrNull(s.value),
        unit,
        source: stringOrNull(s.sourceName),
      };
    }),
  );
  if (passedThrough.size > 0) {
    notes.push(`${[...passedThrough].sort().join(', ')} is not in this server's catalog; its unit is shown as exported.`);
  }
  return rows.sort((a, b) => byTime(a, b) || compareText(a.sub ?? '', b.sub ?? ''));
}

function validTimes(category: string, sample: Record<string, unknown>): boolean {
  if (category === 'state_of_mind') return parseInstant(isRecord(sample.entry) ? sample.entry.time : undefined) !== undefined;
  return parseInstant(sample.startDate) !== undefined && parseInstant(sample.endDate) !== undefined;
}

function groupKey(r: Quantity): string {
  return `${r.date}|${r.sub ?? ''}`;
}

function multiSourceGroups(category: string, rows: Quantity[], bucketed: boolean, notes: string[]): Set<string> {
  const sources = new Map<string, Set<string>>();
  for (const r of rows) {
    const key = groupKey(r);
    const set = sources.get(key) ?? new Set<string>();
    set.add(r.source ?? 'unknown');
    sources.set(key, set);
  }
  const multi = new Set([...sources.entries()].filter(([, set]) => set.size > 1).map(([key]) => key));
  const bySub = new Map<string, { dates: string[]; sources: Set<string> }>();
  for (const key of [...multi].sort()) {
    const [date = '', sub = ''] = key.split('|');
    const entry = bySub.get(sub) ?? { dates: [], sources: new Set<string>() };
    entry.dates.push(date);
    for (const source of sources.get(key) ?? []) entry.sources.add(source);
    bySub.set(sub, entry);
  }
  for (const [sub, entry] of [...bySub.entries()].sort(([a], [b]) => compareText(a, b))) {
    const label = sub === '' ? category : `${category}.${sub}`;
    notes.push(
      `${label} has samples from more than one source (${[...entry.sources].sort().join(', ')}) on ${entry.dates.join(', ')}. They overlap, so adding them up double counts; no cross-source total is computed${bucketed ? ' and sum is null for those buckets' : ''}. get_day has the deduplicated total.`,
    );
  }
  return multi;
}

function quantityTable(category: string, files: DayFile[], args: SamplesArgs, notes: string[]) {
  const rows = quantities(category, files, notes);
  const hasSub = rows.some((r) => r.sub !== null) || SAMPLE_CATALOG[category]?.subUnits !== undefined;
  const units = [...new Set(rows.map((r) => r.unit))];
  const perRowUnit = hasSub || units.length > 1;
  const unit = perRowUnit ? null : (units[0] ?? SAMPLE_CATALOG[category]?.unit ?? null);
  const additive = SAMPLE_CATALOG[category]?.additive === true;
  const multiSource = additive ? multiSourceGroups(category, rows, args.bucket !== 'raw', notes) : new Set<string>();
  if (perRowUnit) notes.push('Each row carries its own unit in the unit column.');

  if (args.bucket === 'raw') {
    const hasEnd = rows.some((r) => r.startMs !== r.endMs);
    const columns = ['start', ...(hasEnd ? ['end'] : []), ...(hasSub ? ['sub'] : []), 'value', ...(perRowUnit ? ['unit'] : []), 'source'];
    const paged = page(rows, args);
    return {
      unit,
      columns,
      units: columns.map((c) => (c === 'value' ? unit : null)),
      ...paged,
      rows: paged.rows.map((r) => [
        at(r.startMs, r.timezone),
        ...(hasEnd ? [at(r.endMs, r.timezone)] : []),
        ...(hasSub ? [r.sub] : []),
        r.value,
        ...(perRowUnit ? [r.unit] : []),
        r.source,
      ]),
    };
  }

  const size = args.bucket;
  const buckets = new Map<string, { startMs: number; timezone: string; sub: string | null; unit: string | null; values: number[]; mixed: boolean }>();
  for (const r of rows) {
    if (r.value === null || !Number.isFinite(r.startMs)) continue;
    const startMs = bucketStartUtcMs(r.startMs, size, r.timezone);
    const key = `${startMs}|${r.sub ?? ''}|${r.unit ?? ''}`;
    const bucket = buckets.get(key) ?? { startMs, timezone: r.timezone, sub: r.sub, unit: r.unit, values: [], mixed: false };
    bucket.values.push(r.value);
    if (multiSource.has(groupKey(r))) bucket.mixed = true;
    buckets.set(key, bucket);
  }
  if (rows.some((r) => r.endMs > r.startMs)) {
    notes.push('A sample that spans an interval is counted wholly in the bucket where it starts.');
  }
  const ordered = [...buckets.values()].sort((a, b) => a.startMs - b.startMs || compareText(a.sub ?? '', b.sub ?? ''));
  const columns = ['start', ...(hasSub ? ['sub'] : []), 'n', 'avg', 'min', 'max', ...(additive ? ['sum'] : []), ...(perRowUnit ? ['unit'] : [])];
  const valueColumns = new Set(['avg', 'min', 'max', 'sum']);
  const paged = page(ordered, args);
  return {
    unit,
    columns,
    units: columns.map((c) => (c === 'n' ? 'samples' : valueColumns.has(c) ? unit : null)),
    ...paged,
    rows: paged.rows.map((b) => {
      const total = b.values.reduce((x, y) => x + y, 0);
      return [
        at(b.startMs, b.timezone),
        ...(hasSub ? [b.sub] : []),
        b.values.length,
        round(total / b.values.length),
        Math.min(...b.values),
        Math.max(...b.values),
        ...(additive ? [b.mixed ? null : round(total)] : []),
        ...(perRowUnit ? [b.unit] : []),
      ];
    }),
  };
}

async function presentCategories(ctx: ToolContext, dates: string[]): Promise<string[]> {
  const found = new Set<string>();
  for (const date of dates) {
    const load = await loadDay(ctx.source, date);
    if (load.status !== 'ok') continue;
    const unavailable = new Set(load.summary.unavailable_categories);
    for (const c of await ctx.source.listSampleCategories(date)) {
      if (c !== 'workouts' && !unavailable.has(c)) found.add(c);
    }
  }
  return [...found].sort();
}

export async function getSamples(ctx: ToolContext, args: SamplesArgs): Promise<unknown> {
  if (args.category === 'workouts') {
    throw new ToolError(
      'use_workout_tools',
      'Workout samples are not returned: that file holds route coordinates.',
      'Use list_workouts for workouts in a range and get_workout for one workout.',
    );
  }
  const validCategory = CATEGORY_PATTERN.test(args.category);
  const days = await listDays(ctx.source);
  const start = parseDateArgument(args.date, days, 'date');
  const end = args.end_date === undefined ? start : parseDateArgument(args.end_date, days, 'end_date');
  if (start > end) {
    throw new ToolError('invalid_date', `end_date ${end} is before date ${start}.`, 'Use YYYY-MM-DD with end_date on or after date.');
  }
  const span = daysInclusive(start, end);
  if (span > MAX_SAMPLE_DAYS) {
    throw new ToolError('range_too_large', `${span} days is more than ${MAX_SAMPLE_DAYS} days of samples.`, `Use an end_date at most ${MAX_SAMPLE_DAYS - 1} days after date, or get_daily_metrics for longer ranges.`);
  }
  const single = span === 1;
  const exported = new Set(days);
  const dates = eachDate(start, end);
  const files: DayFile[] = [];
  const missing: string[] = [];
  const unavailableDays: string[] = [];
  const withoutFile: string[] = [];
  const unsupported: string[] = [];
  const unsupportedVersions: string[] = [];
  const partialDays: string[] = [];
  const timezones: string[] = [];
  const warnings: string[] = [];

  for (const date of dates) {
    if (!exported.has(date)) {
      missing.push(date);
      continue;
    }
    const load = await loadDay(ctx.source, date);
    if (load.status !== 'ok') {
      if (single) throw dayLoadError(load, days, ctx.serverVersion);
      unsupported.push(date);
      if (load.status === 'invalid') warnings.push(`${load.path} cannot be read (${load.reason}).`);
      else if (load.status === 'unsupported') unsupportedVersions.push(load.version);
      else warnings.push(`${date}/summary.json disappeared while it was being read.`);
      continue;
    }
    warnings.push(...load.warnings);
    if (load.summary.unavailable_categories.includes(args.category)) {
      unavailableDays.push(date);
      continue;
    }
    if (!validCategory) {
      withoutFile.push(date);
      continue;
    }
    const read = await ctx.source.readSamples(date, args.category);
    const file = `${date}/samples/${args.category}.json`;
    if (read.kind === 'missing') {
      withoutFile.push(date);
      continue;
    }
    let problem: string | undefined;
    let samples: Record<string, unknown>[] = [];
    if (read.kind === 'invalid') problem = read.reason;
    else if (!isRecord(read.value) || !Array.isArray(read.value.samples)) problem = 'not a samples file';
    else {
      const version = checkSchemaVersion(read.value.schema_version);
      if (version.status === 'invalid') problem = version.reason;
      else if (version.status === 'unsupported') {
        if (single) {
          throw new ToolError('schema_major_unsupported', `${file} uses export schema ${version.version}; this server reads 1.x.`, `pulsecommit-mcp ${ctx.serverVersion} supports schema 1.x. Update the server to read schema ${version.version}.`);
        }
        unsupported.push(date);
        unsupportedVersions.push(version.version);
        continue;
      } else {
        if (version.newerMinor) warnings.push(newerMinorWarning(file, version.version));
        samples = read.value.samples.filter(isRecord);
      }
    }
    if (problem !== undefined) {
      if (single) throw new ToolError('invalid_export_file', `${file} cannot be read: ${problem}.`, `Re-export ${date} from the app or restore ${file}.`);
      unsupported.push(date);
      warnings.push(`${file} cannot be read (${problem}).`);
      continue;
    }
    if (load.partial) partialDays.push(date);
    if (!timezones.includes(load.summary.timezone)) timezones.push(load.summary.timezone);
    files.push({ date, timezone: load.summary.timezone, samples });
  }

  if (files.length === 0 && unsupported.length === 0) {
    if (missing.length === dates.length) {
      throw new ToolError('day_not_found', single ? `No export for ${start}.` : `No export between ${start} and ${end}.`, nearestDays(start, days));
    }
    if (withoutFile.length === 0) {
      throw new ToolError(
        'category_unavailable',
        `${args.category} could not be read from Health when ${unavailableDays.join(', ')} was exported.`,
        'The Health read failed during that export; re-export the day from the app.',
      );
    }
    const present = await presentCategories(ctx, dates.filter((d) => exported.has(d)));
    throw new ToolError(
      'category_not_in_day',
      single ? `${start} has no ${args.category} samples.` : `No day from ${start} to ${end} has ${args.category} samples.`,
      present.length > 0 ? `Sample categories here: ${present.join(', ')}.` : 'These days have no sample files.',
    );
  }

  const badTimes = files.reduce((n, f) => n + f.samples.filter((sample) => !validTimes(args.category, sample)).length, 0);
  if (badTimes > 0) warnings.push(`${badTimes === 1 ? '1 sample has' : `${badTimes} samples have`} timestamps that are not ISO 8601; their times are shown as null.`);
  const notes: string[] = [];
  let table: Record<string, unknown>;
  if (args.category === 'sleep') {
    table = sleepTable(files, args);
    notes.push(
      "Raw sleep samples are filed by start time, so stages that start before midnight are in the previous day's file. Use end_date to read both days. The sleep summary in get_day is dated by wake time.",
    );
  } else if (args.category === 'state_of_mind') {
    table = stateOfMindTable(files, args);
  } else {
    table = quantityTable(args.category, files, args, notes);
    notes.unshift('Raw samples are per source and not deduplicated. Use get_day for daily totals.');
    if (args.bucket !== 'raw') notes.push("Buckets are aligned to local clock time in each day's timezone; start is the bucket start.");
  }
  if (args.bucket !== 'raw' && (args.category === 'sleep' || args.category === 'state_of_mind')) {
    notes.push(`bucket applies to numeric samples; ${args.category} is returned raw.`);
  }
  if (partialDays.length > 0) notes.push(`${partialDays.join(', ')} was exported before the day ended; samples stop at generated_at.`);
  const lists = rangeLists({ missing_days: missing, partial_days: partialDays, unsupported_schema: unsupported });
  if (lists.truncated) notes.push(RANGES_TRUNCATED_NOTE);

  return {
    category: args.category,
    range: { start, end, days: span },
    timezones,
    bucket: args.category === 'sleep' || args.category === 'state_of_mind' ? 'raw' : args.bucket,
    ...table,
    coverage: {
      days_with_samples: files.map((f) => f.date),
      days_missing: missing.length,
      days_partial: partialDays.length,
      days_unsupported: unsupported.length,
      missing_days: lists.ranges.missing_days,
      unavailable_days: unavailableDays,
      days_without_file: withoutFile,
      unsupported_schema: lists.ranges.unsupported_schema,
      partial_days: lists.ranges.partial_days,
      ...(lists.truncated ? { ranges_truncated: true } : {}),
    },
    notes,
    warnings: boundedWarnings([...unsupportedSchemaWarnings(unsupportedVersions), ...warnings]),
  };
}
