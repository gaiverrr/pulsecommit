import type { ExportSource } from '../sources/source.js';

export interface ToolContext {
  source: ExportSource;
  serverVersion: string;
  maxResultChars: number;
  sourceNote?: string;
}

export const READ_ONLY_ANNOTATIONS = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
} as const;
