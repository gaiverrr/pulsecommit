export const EVENT_NAME = 'day.exported';
export const MAX_EVENT_DATES = 400;

export const DAY_EXPORTED_EVENT = {
  name: EVENT_NAME,
  description:
    'One or more days were exported from Pulse Commit. Carries the exported dates only, never health values. Read the data with get_overview and get_day.',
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
      received_at: { type: 'string', format: 'date-time' },
    },
    required: ['dates', 'latest_date', 'days', 'received_at'],
    additionalProperties: false,
  },
} as const;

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
