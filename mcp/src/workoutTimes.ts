import type { ExportSource } from './sources/source.js';
import { workoutFilePath } from './sources/source.js';

export interface FileTimes {
  workout: Record<string, unknown>;
  file?: string;
  filled?: string[];
  warning?: string;
}

function absent(value: unknown): boolean {
  return value === undefined || value === null;
}

export async function withFileTimes(source: ExportSource, date: string, workout: Record<string, unknown>): Promise<FileTimes> {
  if (!absent(workout.start_date) || typeof workout.id !== 'string' || typeof workout.type !== 'string') return { workout };
  const relative = workoutFilePath(workout.id, workout.type);
  if (!relative) return { workout };
  const read = await source.readWorkoutTimes(date, workout.id, workout.type);
  if (read.kind === 'missing') return { workout };
  const file = `${date}/${relative}`;
  if (read.kind === 'invalid') return { workout, warning: `${file} cannot be read (${read.reason}); the workout start is null.` };
  const result: Record<string, unknown> = { ...workout, start_date: read.times.start_date };
  const filled = ['start_date'];
  if (absent(workout.end_date) && read.times.end_date !== undefined) {
    result.end_date = read.times.end_date;
    filled.push('end_date');
  }
  if (absent(workout.duration_seconds) && read.times.duration_seconds !== undefined) {
    result.duration_seconds = read.times.duration_seconds;
    filled.push('duration_seconds');
  }
  return { workout: result, file, filled };
}
