import { CATALOG } from './catalog.js';
import { SUPPORTED_SCHEMA } from './version.js';

export const SCHEMA_URI = 'pulsecommit://schema';

export function schemaMarkdown(): string {
  const rows = Object.entries(CATALOG).flatMap(([category, spec]) =>
    Object.entries(spec.keys).map(
      ([key, k]) => `| \`${category}.${key}\` | ${k.unit ?? '-'} | ${k.type} | ${k.aggregation} |`,
    ),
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
    '## Metrics',
    '',
    'Names are `category.key`. Units are keyed by category: `heart_rate` is exported as `count/min` and reported as `bpm`. Aggregation is how week and month buckets combine days: sum for daily totals, max for daily maxima, min for daily minima, mean otherwise. Timestamps are shown in the day timezone with its offset.',
    '',
    '| Metric | Unit | Type | Aggregation |',
    '|---|---|---|---|',
    ...rows,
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
    '',
  ].join('\n');
}
