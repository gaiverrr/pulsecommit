import { WORKOUT_TYPES } from '../../../mcp/src/schema/catalog.js';

export const EVENT_NAME = 'day.exported';
export const MAX_EVENT_DATES = 400;

export const DAY_EXPORTED_EVENT = {
  name: EVENT_NAME,
  description:
    'One or more days were exported from Pulse Commit. Carries the summary of each exported day: metrics, sleep and workouts for the categories the owner exports. Work from summaries. A date listed in dates but missing from summaries was left out for size; read it with get_day if the server has a repository to read.',
  delivery: ['webhook'],
  inputSchema: {
    type: 'object',
    properties: {},
    additionalProperties: false,
  },
  payloadSchema: {
    type: 'object',
    properties: {
      dates: {
        type: 'array',
        description: 'Exported days, ascending.',
        items: { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2}$' },
        minItems: 1,
        maxItems: MAX_EVENT_DATES,
      },
      latest_date: { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2}$' },
      days: { type: 'integer', minimum: 1, maximum: MAX_EVENT_DATES },
      summaries: {
        type: 'array',
        description: 'Day summaries, ascending by date, newest days kept first when the event would be too large.',
        items: {
          type: 'object',
          properties: {
            date: { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2}$' },
            summary: { type: 'object', description: 'The summary.json object of that day. A missing or null value was not recorded; it is not zero.', additionalProperties: true },
          },
          required: ['date', 'summary'],
          additionalProperties: false,
        },
        maxItems: MAX_EVENT_DATES,
      },
      received_at: { type: 'string', format: 'date-time' },
    },
    required: ['dates', 'latest_date', 'days', 'summaries', 'received_at'],
    additionalProperties: false,
  },
} as const;

export const WORKOUT_EVENT_NAME = 'workout.finished';
export const WORKOUT_KEY_PATTERN = '^pc-workout-[0-9a-f]{12}$';

export const WORKOUT_FINISHED_EVENT = {
  name: WORKOUT_EVENT_NAME,
  description:
    'A workout was saved to Apple Health. Carries the workout summary itself: type, times, duration, distance, energy and heart rate where recorded. It is sent before the daily export of that day exists, so use the event data and do not expect get_workout or get_day to find this workout yet. recorded_intervals_omitted replaces recorded_intervals when the event would exceed 256 KiB.',
  delivery: ['webhook'],
  inputSchema: {
    type: 'object',
    properties: {
      workout_types: {
        type: 'array',
        items: { type: 'string', enum: [...WORKOUT_TYPES] },
        description: 'Only deliver workouts of these types. Omit or pass an empty array to receive every workout.',
      },
    },
    additionalProperties: false,
  },
  payloadSchema: {
    type: 'object',
    properties: {
      date: { type: 'string', pattern: '^\\d{4}-\\d{2}-\\d{2}$', description: 'Local day the workout ended on, in the timezone of the iPhone at send time.' },
      idempotency_key: { type: 'string', pattern: WORKOUT_KEY_PATTERN, description: 'Stable per workout. Join with later daily exports on this, not on date.' },
      workout: {
        type: 'object',
        description: 'Uses the summary.json workout key names. Optional keys are present only when recorded.',
        properties: {
          type: { type: 'string' },
          start_date: { type: 'string', format: 'date-time' },
          end_date: { type: 'string', format: 'date-time' },
        },
        required: ['type', 'start_date', 'end_date'],
        additionalProperties: true,
      },
      workout_text: { type: 'string', description: 'Display text. Do not parse it; use workout.' },
      received_at: { type: 'string', format: 'date-time' },
    },
    required: ['date', 'idempotency_key', 'workout', 'workout_text', 'received_at'],
    additionalProperties: false,
  },
} as const;

export const WORKOUT_TYPE_SET: ReadonlySet<string> = new Set(WORKOUT_TYPES);

export const EVENTS = [DAY_EXPORTED_EVENT, WORKOUT_FINISHED_EVENT] as const;
export const EVENT_NAMES: ReadonlySet<string> = new Set(EVENTS.map((event) => event.name));
export const MAX_EVENT_BYTES = 256 * 1024;

export const ERROR_INVALID_PARAMS = -32602;
export const ERROR_METHOD_NOT_FOUND = -32601;
export const ERROR_CALLBACK_ENDPOINT = -32015;
export const ERROR_LIMIT = -32000;

export interface RpcFailure {
  code: number;
  message: string;
  data?: Record<string, unknown>;
}

export type RpcOutcome = { ok: true; result: Record<string, unknown> } | { ok: false; error: RpcFailure };

export function failure(code: number, message: string, data?: Record<string, unknown>): RpcOutcome {
  return { ok: false, error: data === undefined ? { code, message } : { code, message, data } };
}
