import { type DayLoad, listDays, loadDays } from '../export.js';
import { metricInfo, type ValueType } from '../schema/catalog.js';
import { SUPPORTED_SCHEMA } from '../schema/version.js';
import { daysInclusive, formatLocal } from '../time.js';
import type { ToolContext } from './context.js';

export const OVERVIEW_DESCRIPTION =
  'Start here. Lists the exported date span, missing days, timezones, every metric name (category.key) with its unit and aggregation, sample file categories and workout counts. Reads every summary.json once.';

interface MetricSeen {
  unit: string | null;
  type: ValueType;
  aggregation: string;
  days: number;
  first: string;
  last: string;
}

export async function getOverview(ctx: ToolContext): Promise<unknown> {
  const days = await listDays(ctx.source);
  const loads: DayLoad[] = await loadDays(ctx.source, days);

  const versions = new Set<string>();
  const timezones: string[] = [];
  const warnings: string[] = [];
  const metrics = new Map<string, MetricSeen>();
  const sampleCategories = new Set<string>();
  const byType: Record<string, number> = {};
  let workoutCount = 0;

  for (const load of loads) {
    if (load.status === 'unsupported') {
      versions.add(load.version);
      warnings.push(`${load.date}: export schema ${load.version} is not supported (this server reads ${SUPPORTED_SCHEMA}); the day is skipped.`);
      continue;
    }
    if (load.status === 'invalid') {
      warnings.push(`${load.path} cannot be read (${load.reason}); the day is skipped.`);
      continue;
    }
    if (load.status === 'missing') continue;
    const { summary } = load;
    versions.add(load.version);
    warnings.push(...load.warnings);
    if (!timezones.includes(summary.timezone)) timezones.push(summary.timezone);
    for (const [category, values] of Object.entries(summary.metrics)) {
      for (const [key, value] of Object.entries(values)) {
        if (key === 'unit' || value === null || value === undefined) continue;
        const name = `${category}.${key}`;
        const seen = metrics.get(name);
        if (seen) {
          seen.days += 1;
          seen.last = load.date;
        } else {
          const info = metricInfo(category, key, values.unit, value);
          metrics.set(name, { unit: info.unit, type: info.type, aggregation: info.aggregation, days: 1, first: load.date, last: load.date });
        }
      }
    }
    for (const workout of summary.workouts) {
      workoutCount += 1;
      const type = typeof workout.type === 'string' ? workout.type : 'unknown';
      byType[type] = (byType[type] ?? 0) + 1;
    }
    const unavailable = new Set(summary.unavailable_categories);
    for (const category of await ctx.source.listSampleCategories(load.date)) {
      if (category !== 'workouts' && !unavailable.has(category)) sampleCategories.add(category);
    }
  }

  const first = days[0];
  const last = days[days.length - 1];
  const lastLoad = loads[loads.length - 1];
  const latest =
    last === undefined
      ? null
      : lastLoad?.status === 'ok'
        ? {
            date: last,
            generated_at: formatLocal(lastLoad.summary.generated_at, lastLoad.summary.timezone),
            partial: lastLoad.partial,
          }
        : { date: last, generated_at: null, partial: null };

  return {
    source: ctx.source.kind,
    ...(ctx.sourceNote === undefined ? {} : { source_note: ctx.sourceNote }),
    server_version: ctx.serverVersion,
    supported_schema: SUPPORTED_SCHEMA,
    schema_versions: [...versions].sort(),
    days: {
      first: first ?? null,
      last: last ?? null,
      count: days.length,
      missing_in_span: first && last ? daysInclusive(first, last) - days.length : 0,
    },
    latest,
    timezones,
    metrics: {
      columns: ['metric', 'unit', 'type', 'days_with_data', 'first', 'last', 'aggregation'],
      rows: [...metrics.entries()]
        .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
        .map(([name, m]) => [name, m.unit, m.type, m.days, m.first, m.last, m.aggregation]),
    },
    sample_categories: [...sampleCategories].sort(),
    workouts: {
      count: workoutCount,
      by_type: Object.fromEntries(Object.entries(byType).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))),
    },
    warnings,
  };
}
