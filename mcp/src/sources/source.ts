import { parseInstant } from '../time.js';

export type JsonRead =
  | { kind: 'ok'; value: unknown }
  | { kind: 'missing' }
  | { kind: 'invalid'; reason: string };

export interface WorkoutTimes {
  start_date: string;
  end_date?: string;
  duration_seconds?: number;
}

export type WorkoutTimesRead =
  | { kind: 'ok'; times: WorkoutTimes }
  | { kind: 'missing' }
  | { kind: 'invalid'; reason: string };

export const MAX_WORKOUT_FILE_BYTES = 1024 * 1024;
export const WORKOUT_FILE = /^workouts\/[A-Za-z0-9-]{1,128}-[a-z0-9-]{1,64}\.json$/;
const WORKOUT_ID = /^[A-Za-z0-9-]{1,128}$/;
const WORKOUT_TYPE = /^[a-z0-9_]{1,64}$/;

export const WORKOUT_FILE_TOO_LARGE: WorkoutTimesRead = { kind: 'invalid', reason: `larger than ${MAX_WORKOUT_FILE_BYTES / 1024 / 1024} MiB` };

export function workoutFilePath(id: string, type: string): string | undefined {
  if (!WORKOUT_ID.test(id) || !WORKOUT_TYPE.test(type)) return undefined;
  return `workouts/${id}-${type.replace(/_/g, '-')}.json`;
}

export function pickWorkoutTimes(text: string, id: string): WorkoutTimesRead {
  let value: unknown;
  try {
    value = JSON.parse(text);
  } catch {
    return { kind: 'invalid', reason: 'not valid JSON' };
  }
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return { kind: 'invalid', reason: 'not a JSON object' };
  const record = value as Record<string, unknown>;
  if (record.id !== undefined && record.id !== id) return { kind: 'invalid', reason: 'its id does not match the summary' };
  const start = record.start_date;
  if (typeof start !== 'string' || parseInstant(start) === undefined) return { kind: 'invalid', reason: 'no valid start_date' };
  const times: WorkoutTimes = { start_date: start };
  const end = record.end_date;
  if (typeof end === 'string' && parseInstant(end) !== undefined) times.end_date = end;
  const duration = record.duration_seconds;
  if (typeof duration === 'number' && Number.isFinite(duration) && duration >= 0) times.duration_seconds = duration;
  return { kind: 'ok', times };
}

export type DayFile = 'summary.json' | 'summary.md';

export interface ExportSource {
  readonly kind: 'local' | 'github' | 'demo';
  readonly openWorld: boolean;
  describe(): Promise<string>;
  revision?(): Promise<string>;
  listDays(): Promise<string[]>;
  readJson(date: string, file: 'summary.json'): Promise<JsonRead>;
  readText(date: string, file: 'summary.md'): Promise<string | undefined>;
  listSampleCategories(date: string): Promise<string[]>;
  readSamples(date: string, category: string): Promise<JsonRead>;
  readWorkoutTimes(date: string, id: string, type: string): Promise<WorkoutTimesRead>;
}

export class SourceError extends Error {
  constructor(
    message: string,
    readonly hint: string,
  ) {
    super(message);
  }
}
