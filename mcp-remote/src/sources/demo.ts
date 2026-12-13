import { isCalendarDate } from '../../../mcp/src/time.js';
import {
  type ExportSource,
  type JsonRead,
  MAX_WORKOUT_FILE_BYTES,
  pickWorkoutTimes,
  WORKOUT_FILE_TOO_LARGE,
  workoutFilePath,
  type WorkoutTimesRead,
} from '../../../mcp/src/sources/source.js';

const DAY_NAME = /^\d{4}-\d{2}-\d{2}$/;
const SAMPLE_CATEGORY = /^[a-z0-9_]+$/;

function parse(text: string | undefined): JsonRead {
  if (text === undefined) return { kind: 'missing' };
  try {
    return { kind: 'ok', value: JSON.parse(text) };
  } catch {
    return { kind: 'invalid', reason: 'not valid JSON' };
  }
}

export class DemoSource implements ExportSource {
  readonly kind = 'demo' as const;
  readonly openWorld = false;
  private readonly days: string[];

  constructor(private readonly files: Record<string, string>) {
    const days = new Set<string>();
    for (const path of Object.keys(files)) {
      const [day, file] = path.split('/');
      if (day !== undefined && file === 'summary.json' && DAY_NAME.test(day) && isCalendarDate(day)) days.add(day);
    }
    this.days = [...days].sort();
  }

  async describe(): Promise<string> {
    return `Synthetic demo data: ${this.days.length} generated days that belong to no real person. Set GITHUB_REPO and GITHUB_TOKEN on the Worker to read a real export.`;
  }

  async listDays(): Promise<string[]> {
    return this.days;
  }

  async readJson(date: string, file: 'summary.json'): Promise<JsonRead> {
    return parse(this.files[`${date}/${file}`]);
  }

  async readText(date: string, file: 'summary.md'): Promise<string | undefined> {
    return this.files[`${date}/${file}`];
  }

  async listSampleCategories(date: string): Promise<string[]> {
    const prefix = `${date}/samples/`;
    return Object.keys(this.files)
      .filter((path) => path.startsWith(prefix) && path.endsWith('.json'))
      .map((path) => path.slice(prefix.length, -'.json'.length))
      .filter((category) => SAMPLE_CATEGORY.test(category))
      .sort();
  }

  async readSamples(date: string, category: string): Promise<JsonRead> {
    if (!SAMPLE_CATEGORY.test(category) || category === 'workouts') {
      throw new Error(`Refusing sample category: ${JSON.stringify(category)}`);
    }
    return parse(this.files[`${date}/samples/${category}.json`]);
  }

  async readWorkoutTimes(date: string, id: string, type: string): Promise<WorkoutTimesRead> {
    const relative = workoutFilePath(id, type);
    if (!relative) return { kind: 'missing' };
    const text = this.files[`${date}/${relative}`];
    if (text === undefined) return { kind: 'missing' };
    if (text.length > MAX_WORKOUT_FILE_BYTES) return WORKOUT_FILE_TOO_LARGE;
    return pickWorkoutTimes(text, id);
  }
}
