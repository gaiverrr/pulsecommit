export type ErrorCode =
  | 'day_not_found'
  | 'category_not_in_day'
  | 'category_unavailable'
  | 'unknown_metric'
  | 'metric_not_numeric'
  | 'unknown_workout_type'
  | 'workout_not_found'
  | 'use_workout_tools'
  | 'range_too_large'
  | 'result_too_large'
  | 'invalid_date'
  | 'schema_major_unsupported'
  | 'invalid_export_file'
  | 'source_unreachable'
  | 'github_auth'
  | 'github_rate_limited'
  | 'read_budget_exhausted';

export class ToolError extends Error {
  constructor(
    readonly code: ErrorCode,
    message: string,
    readonly hint: string,
  ) {
    super(message);
  }

  body(): { error: { code: ErrorCode; message: string; hint: string } } {
    return { error: { code: this.code, message: this.message, hint: this.hint } };
  }
}
