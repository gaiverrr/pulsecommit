import type { CallToolResult } from '@modelcontextprotocol/server';
import { ToolError } from './errors.js';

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
