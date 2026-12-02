import type { CallToolResult } from '@modelcontextprotocol/server';
import { ToolError } from './errors.js';
import type { DayNotice } from './export.js';
import { NEWEST_KNOWN_MINOR, SUPPORTED_MAJOR, SUPPORTED_SCHEMA } from './schema/version.js';
import { dateRanges } from './time.js';

export const MAX_COVERAGE_RANGES = 100;
export const MAX_WARNINGS = 20;
export const MAX_LISTED_VALUES = 3;
export const RANGES_TRUNCATED_NOTE = `Coverage date lists keep only their newest ${MAX_COVERAGE_RANGES} ranges each; the days_* counts are exact for the whole range.`;
export const DAILY_RANGES_TRUNCATED_NOTE = `Coverage date lists keep only their newest ${MAX_COVERAGE_RANGES} ranges each, and the category lists in coverage.unavailable share one cap of ${MAX_COVERAGE_RANGES}; the days_* counts are exact for the whole range.`;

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

export function listSome(values: string[]): string {
  const distinct = [...new Set(values)].sort(compareText);
  const shown = distinct.slice(0, MAX_LISTED_VALUES).join(', ');
  return distinct.length > MAX_LISTED_VALUES ? `${shown} and ${distinct.length - MAX_LISTED_VALUES} more` : shown;
}

export class RangeWarnings {
  private readonly unsupported: string[] = [];
  private readonly problems: string[] = [];
  private readonly notices: Record<DayNotice['kind'], DayNotice[]> = { newer_schema: [], unknown_timezone: [], bad_timestamps: [] };
  private readonly other: string[] = [];

  unsupportedSchema(version: string): void {
    this.unsupported.push(version);
  }

  problem(text: string): void {
    this.problems.push(text);
  }

  day(notices: DayNotice[]): void {
    for (const notice of notices) this.notices[notice.kind].push(notice);
  }

  info(text: string): void {
    this.other.push(text);
  }

  list(): string[] {
    return boundedWarnings([...this.unsupportedLine(), ...this.problems, ...this.noticeLines(), ...this.other]);
  }

  private unsupportedLine(): string[] {
    const n = this.unsupported.length;
    if (n === 0) return [];
    const days = n === 1 ? '1 day has' : `${n} days have`;
    return [`${days} export schema ${listSome(this.unsupported)} (this server reads ${SUPPORTED_SCHEMA}) and ${n === 1 ? 'is' : 'are'} left out; see coverage.unsupported_schema.`];
  }

  private noticeLines(): string[] {
    const { newer_schema: newer, unknown_timezone: zones, bad_timestamps: times } = this.notices;
    const lines: string[] = [];
    if (newer.length > 0) {
      lines.push(onlyText(newer) ?? `${newer.length} days have schema_version ${listSome(newer.map((n) => n.value))}, newer than ${SUPPORTED_MAJOR}.${NEWEST_KNOWN_MINOR}; fields this server does not know are ignored.`);
    }
    if (zones.length > 0) {
      lines.push(onlyText(zones) ?? `${zones.length} days have an unknown timezone (${listSome(zones.map((n) => n.value))}); their times are shown in UTC.`);
    }
    if (times.length > 0) {
      const total = times.reduce((sum, n) => sum + n.count, 0);
      lines.push(onlyText(times) ?? `${times.length} days have summary.json timestamps that are not ISO 8601 (${total} in all); they are shown as null.`);
    }
    return lines;
  }
}

function onlyText(notices: DayNotice[]): string | undefined {
  return notices.length === 1 ? notices[0]?.text : undefined;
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
