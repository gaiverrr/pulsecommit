import type { CallToolResult } from '@modelcontextprotocol/server';
import { ToolError } from './errors.js';
import { dateRanges } from './time.js';

export const MAX_COVERAGE_RANGES = 100;
export const RANGES_TRUNCATED_NOTE = `Coverage date lists keep the newest ${MAX_COVERAGE_RANGES} ranges each; the day counts cover the whole range.`;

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
