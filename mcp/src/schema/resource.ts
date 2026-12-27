import { CATALOG, SOURCE_TOTALS_MEANING } from './catalog.js';
import { SUPPORTED_SCHEMA } from './version.js';

export const SCHEMA_URI = 'pulsecommit://schema';

export function schemaMarkdown(): string {
  const rows = new Map<string, { categories: string[]; keys: string[]; columns: string }>();
  for (const [category, spec] of Object.entries(CATALOG)) {
    const groups = new Map<string, string[]>();
    for (const [key, k] of Object.entries(spec.keys)) {
      const columns = `${k.unit ?? '-'} | ${k.type} | ${k.aggregation}`;
      groups.set(columns, [...(groups.get(columns) ?? []), key]);
    }
    for (const [columns, keys] of groups) {
      const shared = keys.length > 1 || keys.every((key) => key.startsWith('baseline_') || key === 'sample_count');
      const id = shared ? `${keys.join(',')}|${columns}` : `${category}.${keys[0]}`;
      const row = rows.get(id);
      if (row) row.categories.push(category);
      else rows.set(id, { categories: [category], keys, columns });
    }
  }
  const braced = (names: string[]) => (names.length === 1 ? names[0] : `{${names.join(',')}}`);
  const metricRows = [...rows.values()].map(
    (row) => `| \`${braced(row.categories)}.${braced(row.keys)}\` | ${row.columns} |`,
  );
  const wakeDated = Object.entries(CATALOG)
    .filter(([, spec]) => spec.wakeDated)
    .map(([category]) => `\`${category}\``)
    .join(', ');
  return [
    '# Pulse Commit export schema',
    '',
    `Supported export schema: ${SUPPORTED_SCHEMA}. Files with another major version are not read.`,
    '',
    '## Layout',
    '',
    '```',
    '[<subdir>/]<YYYY-MM-DD>/',
    '  summary.json        authority for what the day contains',
    '  summary.md          the text the app produced',
    '  samples/<category>.json',
    '  workouts/<id>-<type-slug>.json',
    '```',
    '',
    'The folder name is the local day in the export timezone. Files are never deleted by a re-export, so `summary.json` decides which workouts and sample files count. A sample file for a category in `unavailable_categories` is ignored.',
    '',
    'Optional agent files next to the day folders (`latest.json`, `index.json`, `daily.csv`, `README.md` and the weekly digests in `weekly/`) are for readers without this server. It does not read them: days come only from `<YYYY-MM-DD>/summary.json`.',
    '',
    '## Metrics',
    '',
    'Names are `category.key`; `{a,b}` lists several names with the same unit, type and aggregation. Units are keyed by category: `heart_rate` is exported as `count/min` and reported as `bpm`. Aggregation is how week and month buckets combine days: sum for daily totals, max for daily maxima and flags, min for daily minima, last for the value of the latest day in the bucket, mean otherwise. Timestamps are shown in the day timezone with its offset.',
    '',
    '| Metric | Unit | Type | Aggregation |',
    '|---|---|---|---|',
    ...metricRows,
    '',
    'A key added by a later 1.x export is accepted as a mean-type number with the category unit, or no unit for `mixed` categories.',
    '',
    '## Reading rules',
    '',
    `- Day boundaries: ${wakeDated} summaries are dated by wake time; raw sample files are bucketed by sample start. The summary date is the authority for every tool here.`,
    '- Summary totals are deduplicated by HealthKit. Raw samples are per source; summing them across iPhone and Watch double counts.',
    '- A missing value is `null`, never `0`. Reasons: no folder for the day, the key is absent (no data or category disabled; the export cannot tell these apart), the category is in `unavailable_categories` (the Health read failed during that export), or the day has an unsupported schema.',
    '- A day exported before it ended carries `partial: true`. It is still returned and counted in statistics unless `exclude_partial` is true.',
    '- `samples/workouts.json` is never returned. Route coordinates are not read in this version.',
    '- `workouts/<id>-<type-slug>.json` is read only when the summary entry has no `start_date` (older exports). Only `start_date`, `end_date` and `duration_seconds` are taken from it; values in `summary.json` win.',
    '- Use `vo2_max.value` for trends. `latest_value` repeats an older measurement (see `latest_measured_at`, `latest_age_days`).',
    "- `baseline_*` and `deviation_*` are Pulse Commit's arithmetic over the previous 28 local days, not Apple's.",
    '- `*_history_limited` is `1` when the window was cut by limited Health history, absent otherwise.',
    `- \`source_totals\` (shown by \`get_day\`): ${SOURCE_TOTALS_MEANING}`,
    "- Workout `source_name` is the app or device that saved it (a Watch name can include a person's name). With `heart_rate_method` `samples_in_window`, avg and max come from readings in the workout window; max can understate the peak.",
    '',
  ].join('\n');
}
