import type { CallToolResult } from '@modelcontextprotocol/server';
import { ToolError } from './errors.js';
import { SUPPORTED_SCHEMA } from './schema/version.js';
import { dateRanges } from './time.js';

export const MAX_COVERAGE_RANGES = 100;
export const MAX_WARNINGS = 20;
export const RANGES_TRUNCATED_NOTE = `Coverage date lists keep only their newest ranges: at most ${MAX_COVERAGE_RANGES} per list, and ${MAX_COVERAGE_RANGES} across all categories in coverage.unavailable. The days_* counts are exact for the whole range.`;

export function rangeLists<K extends string>(lists: Record<K, string[]>): { ranges: Record<K, [string, string][]>; truncated: boolean } {
  let truncated = false;
  const ranges = {} as Record<K, [string, string][]>;
  for (const key of Object.keys(lists) as K[]) {
    const all = dateRanges(lists[key]);
    if (all.length > MAX_COVERAGE_RANGES) truncated = true;
    ranges[key] = all.slice(-MAX_COVERAGE_RANGES);
  }
  return { ranges, truncated };
}

export function sharedRangeLists<K extends string>(lists: Record<K, string[]>): { ranges: Record<K, [string, string][]>; truncated: boolean } {
  const keys = Object.keys(lists) as K[];
  const all = keys.flatMap((key) => dateRanges(lists[key]).map((range) => ({ key, range })));
  const newestFirst = [...all].sort((a, b) => compareText(b.range[1], a.range[1]) || compareText(a.key, b.key));
  const kept = new Set(newestFirst.slice(0, MAX_COVERAGE_RANGES));
  const ranges = {} as Record<K, [string, string][]>;
  for (const key of keys) ranges[key] = [];
  for (const entry of all) if (kept.has(entry)) ranges[entry.key].push(entry.range);
  return { ranges, truncated: all.length > MAX_COVERAGE_RANGES };
}

export function unsupportedSchemaWarnings(versions: string[]): string[] {
  if (versions.length === 0) return [];
  const distinct = [...new Set(versions)].sort().join(', ');
  const days = versions.length === 1 ? '1 day has' : `${versions.length} days have`;
  return [`${days} export schema ${distinct} (this server reads ${SUPPORTED_SCHEMA}) and ${versions.length === 1 ? 'is' : 'are'} left out; see coverage.unsupported_schema.`];
}

export function boundedWarnings(warnings: string[]): string[] {
  const unique = [...new Set(warnings)];
  if (unique.length <= MAX_WARNINGS) return unique;
  const shown = unique.slice(0, MAX_WARNINGS - 1);
  return [...shown, `${unique.length - shown.length} more warnings are not shown.`];
}

function compareText(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

export function textResult(payload: unknown, isError = false): CallToolResult {
  const result: CallToolResult = { content: [{ type: 'text', text: JSON.stringify(payload) }] };
  if (isError) result.isError = true;
  return result;
}

export function errorResult(error: ToolError): CallToolResult {
  return textResult(error.body(), true);
}

export function budgetedResult(payload: unknown, maxChars: number, fix: string): CallToolResult {
  const text = JSON.stringify(payload);
  if (text.length > maxChars) {
    return errorResult(
      new ToolError(
        'result_too_large',
        `The result is ${text.length} characters; the limit is ${maxChars}.`,
        fix,
      ),
    );
  }
  return { content: [{ type: 'text', text }] };
}

export function round(value: number, digits = 2): number {
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
}
