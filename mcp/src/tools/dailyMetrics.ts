import { ToolError } from '../errors.js';
import { type DayLoad, listDays, loadDayMap, parseDateArgument } from '../export.js';
import { boundedWarnings, RANGES_TRUNCATED_NOTE, rangeLists, round, sharedRangeLists, unsupportedSchemaWarnings } from '../output.js';
import { CATALOG, catalogMetricNames, metricInfo, type MetricInfo } from '../schema/catalog.js';
import { addDays, daysInclusive, eachDate, formatLocalClock, isoWeekLabel, monthLabel } from '../time.js';
import type { ToolContext } from './context.js';

export const DAILY_METRICS_DESCRIPTION =
  'One or more metrics (category.key names from get_overview) over a date range as one table, one row per day or per ISO week or month, with per-metric stats and coverage (missing, partial, unavailable days). Use this instead of repeated get_day calls. Buckets sum daily totals, take the max of maxima and average the rest.';

export const MAX_DAY_ROWS = 366;
export const MAX_RANGE_DAYS = 3660;
const DEFAULT_DAYS = 30;
const METRIC_NAME = /^[a-z0-9_]+\.[a-z0-9_]+$/;
const TIMESTAMP_METRICS = new Set(['sleep.sleep_start', 'sleep.sleep_end']);

export function dailyMetricsTooLargeFix(granularity: DailyMetricsArgs['granularity']): string {
  if (granularity === 'day') return 'Ask for fewer metrics, use granularity "week" or "month", or a shorter range.';
  if (granularity === 'week') return 'Ask for fewer metrics, use granularity "month", or a shorter range.';
  return 'Ask for fewer metrics or a shorter range.';
}

export interface DailyMetricsArgs {
  metrics: string[];
  start_date?: string;
  end_date?: string;
  days?: number;
  granularity: 'day' | 'week' | 'month';
  exclude_partial: boolean;
}

interface ResolvedMetric {
  name: string;
  category: string;
  key: string;
  info: MetricInfo;
}

interface DayCell {
  date: string;
  load?: DayLoad;
  partial: boolean;
  values: (number | string | null)[];
}

function levenshtein(a: string, b: string): number {
  const prev = Array.from({ length: b.length + 1 }, (_, i) => i);
  for (let i = 1; i <= a.length; i++) {
    let diag = prev[0] as number;
    prev[0] = i;
    for (let j = 1; j <= b.length; j++) {
      const temp = prev[j] as number;
      prev[j] = Math.min((prev[j] as number) + 1, (prev[j - 1] as number) + 1, diag + (a[i - 1] === b[j - 1] ? 0 : 1));
      diag = temp;
    }
  }
  return prev[b.length] as number;
}

function closest(name: string, candidates: string[]): string[] {
  return [...new Set(candidates)]
    .map((c) => ({ c, d: levenshtein(name, c) }))
    .sort((x, y) => x.d - y.d || (x.c < y.c ? -1 : x.c > y.c ? 1 : 0))
    .slice(0, 5)
    .map((x) => x.c);
}

export function resolveRange(args: Pick<DailyMetricsArgs, 'start_date' | 'end_date' | 'days'>, days: string[], notes: string[]): { start: string; end: string } {
  const daysGiven = args.days !== undefined;
  const length = args.days ?? DEFAULT_DAYS;
  let start: string;
  let end: string;
  if (args.start_date !== undefined && args.end_date !== undefined) {
    start = parseDateArgument(args.start_date, days, 'start_date');
    end = parseDateArgument(args.end_date, days, 'end_date');
    if (daysGiven) notes.push('days was ignored because start_date and end_date were both given.');
  } else if (args.start_date !== undefined) {
    start = parseDateArgument(args.start_date, days, 'start_date');
    end = daysGiven ? addDays(start, length - 1) : parseDateArgument('latest', days, 'end_date');
    if (start > end) {
      throw new ToolError('invalid_date', `start_date ${start} is after the latest exported day ${end}.`, 'Use a start_date on or before the latest exported day, or pass days or end_date.');
    }
  } else {
    end = parseDateArgument(args.end_date ?? 'latest', days, 'end_date');
    start = addDays(end, -(length - 1));
  }
  if (start > end) {
    throw new ToolError('invalid_date', `start_date ${start} is after end_date ${end}.`, 'Use YYYY-MM-DD with start_date on or before end_date.');
  }
  return { start, end };
}

async function seenMetricNames(ctx: ToolContext, days: string[]): Promise<Map<string, unknown>> {
  const seen = new Map<string, unknown>();
  const loads = await loadDayMap(ctx.source, days);
  for (const date of days) {
    const load = loads.get(date) as DayLoad;
    if (load.status !== 'ok') continue;
    for (const [category, values] of Object.entries(load.summary.metrics)) {
      for (const [key, value] of Object.entries(values)) {
        if (key === 'unit' || value === null || value === undefined) continue;
        const name = `${category}.${key}`;
        if (!seen.has(name)) seen.set(name, { value, unit: values.unit });
      }
    }
  }
  return seen;
}

async function resolveMetrics(ctx: ToolContext, names: string[], days: string[], notes: string[]): Promise<ResolvedMetric[]> {
  const unique = [...new Set(names)];
  if (unique.length < names.length) notes.push('Repeated metric names were listed once.');
  const catalogNames = new Set(catalogMetricNames());
  let seen: Map<string, unknown> | undefined;
  const resolved: ResolvedMetric[] = [];
  for (const name of unique) {
    const [category = '', key = ''] = name.split('.');
    if (METRIC_NAME.test(name) && catalogNames.has(name)) {
      resolved.push({ name, category, key, info: metricInfo(category, key) });
      continue;
    }
    seen ??= await seenMetricNames(ctx, days);
    const sample = METRIC_NAME.test(name) ? (seen.get(name) as { value: unknown; unit: unknown } | undefined) : undefined;
    if (!sample) {
      const suggestions = closest(name, [...catalogNames, ...seen.keys()]);
      throw new ToolError('unknown_metric', `No exported day has the metric ${JSON.stringify(name)}.`, `Closest names: ${suggestions.join(', ')}. get_overview lists every metric.`);
    }
    const info = metricInfo(category, key, sample.unit, sample.value);
    resolved.push({ name, category, key, info });
    if (info.type === 'number') {
      notes.push(`${name} is not in this server's catalog; it is treated as a mean-type number with unit ${JSON.stringify(info.unit)}.`);
    }
  }
  for (const metric of resolved) {
    const allowed = metric.info.type === 'number' || (metric.info.type === 'timestamp' && TIMESTAMP_METRICS.has(metric.name));
    if (!allowed) {
      throw new ToolError('metric_not_numeric', `${metric.name} is a text value and cannot be put in a range table.`, 'Use get_day to read it for one day.');
    }
  }
  return resolved;
}

function cellValue(metric: ResolvedMetric, load: Extract<DayLoad, { status: 'ok' }>): number | string | null {
  const raw = load.summary.metrics[metric.category]?.[metric.key];
  if (metric.info.type === 'timestamp') return formatLocalClock(raw, load.summary.timezone);
  return typeof raw === 'number' && Number.isFinite(raw) ? raw : null;
}

function aggregate(values: number[], aggregation: string): number | null {
  if (values.length === 0) return null;
  if (aggregation === 'max') return Math.max(...values);
  if (aggregation === 'min') return Math.min(...values);
  const total = values.reduce((a, b) => a + b, 0);
  return round(aggregation === 'sum' ? total : total / values.length);
}

function bucketLabel(date: string, granularity: 'week' | 'month'): string {
  return granularity === 'week' ? isoWeekLabel(date) : monthLabel(date);
}

export async function getDailyMetrics(ctx: ToolContext, args: DailyMetricsArgs): Promise<unknown> {
  const days = await listDays(ctx.source);
  const notes: string[] = [];
  const { start, end } = resolveRange(args, days, notes);
  const span = daysInclusive(start, end);
  if (args.granularity === 'day' && span > MAX_DAY_ROWS) {
    throw new ToolError('range_too_large', `${span} days is more than ${MAX_DAY_ROWS} day rows.`, `Use granularity "week" or "month" (up to ${MAX_RANGE_DAYS} days), or a range of ${MAX_DAY_ROWS} days or fewer.`);
  }
  if (span > MAX_RANGE_DAYS) {
    throw new ToolError('range_too_large', `${span} days is more than the ${MAX_RANGE_DAYS}-day limit.`, `Use a range of ${MAX_RANGE_DAYS} days or fewer.`);
  }
  const metrics = await resolveMetrics(ctx, args.metrics, days, notes);

  const exported = new Set(days);
  const cells: DayCell[] = [];
  const missingDays: string[] = [];
  const partialDays: string[] = [];
  const unsupported: string[] = [];
  const unsupportedVersions: string[] = [];
  const unavailable: Record<string, string[]> = {};
  const warnings: string[] = [];
  let ambiguousNull = false;
  const loads = await loadDayMap(ctx.source, eachDate(start, end).filter((date) => exported.has(date)));

  for (const date of eachDate(start, end)) {
    if (!exported.has(date)) {
      missingDays.push(date);
      cells.push({ date, partial: false, values: metrics.map(() => null) });
      continue;
    }
    const load = loads.get(date) as DayLoad;
    if (load.status !== 'ok') {
      unsupported.push(date);
      if (load.status === 'invalid') warnings.push(`${load.path} cannot be read (${load.reason}).`);
      if (load.status === 'unsupported') unsupportedVersions.push(load.version);
      if (load.status === 'missing') warnings.push(`${date}/summary.json disappeared while it was being read.`);
      cells.push({ date, load, partial: false, values: metrics.map(() => null) });
      continue;
    }
    warnings.push(...load.warnings);
    if (load.partial) partialDays.push(date);
    const unavailableHere = new Set(load.summary.unavailable_categories);
    const values = metrics.map((metric) => {
      if (unavailableHere.has(metric.category)) {
        const list = (unavailable[metric.category] ??= []);
        if (!list.includes(date)) list.push(date);
        return null;
      }
      const value = cellValue(metric, load);
      if (value === null) ambiguousNull = true;
      return value;
    });
    cells.push({ date, load, partial: load.partial, values });
  }

  const counts = (cell: DayCell) => !(args.exclude_partial && cell.partial);
  const units = metrics.map((m) => m.info.unit);

  const statsRows = metrics.flatMap((metric, i) => {
    if (metric.info.type !== 'number') return [];
    const values = cells.filter(counts).map((c) => c.values[i]).filter((v): v is number => typeof v === 'number');
    const n = values.length;
    return [[
      metric.name,
      metric.info.unit,
      metric.info.aggregation,
      n,
      n ? round(values.reduce((a, b) => a + b, 0) / n) : null,
      n ? Math.min(...values) : null,
      n ? Math.max(...values) : null,
      metric.info.aggregation === 'sum' && n ? round(values.reduce((a, b) => a + b, 0)) : null,
      n ? values[0] : null,
      n ? values[n - 1] : null,
    ]];
  });

  let table: { columns: string[]; units: (string | null)[]; rows: unknown[][] };
  if (args.granularity === 'day') {
    table = {
      columns: ['date', ...metrics.map((m) => m.name), 'partial'],
      units: [null, ...units, null],
      rows: cells.map((c) => [c.date, ...c.values, c.load?.status === 'ok' ? c.partial : null]),
    };
  } else {
    const granularity = args.granularity;
    const buckets = new Map<string, DayCell[]>();
    for (const cell of cells) {
      const label = bucketLabel(cell.date, granularity);
      const list = buckets.get(label) ?? [];
      list.push(cell);
      buckets.set(label, list);
    }
    table = {
      columns: ['period', 'start', 'end', ...metrics.map((m) => m.name), ...metrics.map((m) => `${m.name}.days_present`), 'days_partial'],
      units: [null, null, null, ...units, ...metrics.map(() => 'days'), 'days'],
      rows: [...buckets.entries()].map(([label, list]) => {
        const present = metrics.map((_, i) => list.filter(counts).map((c) => c.values[i]).filter((v) => v !== null && v !== undefined));
        return [
          label,
          list[0]?.date,
          list[list.length - 1]?.date,
          ...metrics.map((m, i) =>
            m.info.type === 'number' ? aggregate((present[i] ?? []).filter((v): v is number => typeof v === 'number'), m.info.aggregation) : null,
          ),
          ...present.map((p) => p.length),
          list.filter((c) => c.partial).length,
        ];
      }),
    };
    if (metrics.some((m) => m.info.type === 'timestamp')) {
      notes.push('Sleep start and end times are shown per day only; week and month buckets leave them null.');
    }
  }

  if (metrics.some((m) => m.info.type === 'timestamp')) {
    notes.push('sleep.sleep_start and sleep.sleep_end are local HH:MM in each day\'s timezone and have no statistics.');
  }
  if (ambiguousNull) {
    notes.push('A null on an exported day means the key is absent: no data that day, or the category was off in the export. The export does not tell these apart.');
  }
  const wakeDated = [...new Set(metrics.map((m) => m.category))].filter((c) => CATALOG[c]?.wakeDated);
  if (wakeDated.length > 0) {
    notes.push(`${wakeDated.join(', ')} values are dated by wake time: a night belongs to the morning it ended.`);
  }
  if (partialDays.length > 0) {
    notes.push(
      args.exclude_partial
        ? 'Partial days keep their values in day rows but are left out of stats and bucket values.'
        : 'Partial days are counted in stats and buckets; pass exclude_partial: true to leave them out.',
    );
  }
  const lists = rangeLists({ missing_days: missingDays, partial_days: partialDays, unsupported_schema: unsupported });
  const unavailableLists = sharedRangeLists(unavailable);
  const truncated = lists.truncated || unavailableLists.truncated;
  if (truncated) notes.push(RANGES_TRUNCATED_NOTE);

  return {
    range: { start, end, days: span },
    granularity: args.granularity,
    ...table,
    stats: {
      columns: ['metric', 'unit', 'aggregation', 'n', 'mean', 'min', 'max', 'sum', 'first', 'last'],
      rows: statsRows,
    },
    coverage: {
      days_expected: span,
      days_exported: span - missingDays.length,
      days_missing: missingDays.length,
      days_partial: partialDays.length,
      days_unsupported: unsupported.length,
      days_unavailable: Object.fromEntries(Object.entries(unavailable).map(([category, list]) => [category, list.length])),
      missing_days: lists.ranges.missing_days,
      partial_days: lists.ranges.partial_days,
      unavailable: unavailableLists.ranges,
      unsupported_schema: lists.ranges.unsupported_schema,
      ...(truncated ? { ranges_truncated: true } : {}),
    },
    notes,
    warnings: boundedWarnings([...unsupportedSchemaWarnings(unsupportedVersions), ...warnings]),
  };
}
