export type JsonRead =
  | { kind: 'ok'; value: unknown }
  | { kind: 'missing' }
  | { kind: 'invalid'; reason: string };

export type DayFile = 'summary.json' | 'summary.md';

export interface ExportSource {
  readonly kind: 'local' | 'github';
  readonly openWorld: boolean;
  describe(): Promise<string>;
  listDays(): Promise<string[]>;
  readJson(date: string, file: 'summary.json'): Promise<JsonRead>;
  readText(date: string, file: 'summary.md'): Promise<string | undefined>;
  listSampleCategories(date: string): Promise<string[]>;
  readSamples(date: string, category: string): Promise<JsonRead>;
}

export class SourceError extends Error {
  constructor(
    message: string,
    readonly hint: string,
  ) {
    super(message);
  }
}
