import { offsetMinutes } from './time.js';

export type BucketSize = '5min' | '15min' | 'hour';

const BUCKET_MS: Record<BucketSize, number> = { '5min': 300_000, '15min': 900_000, hour: 3_600_000 };

export function bucketStartUtcMs(epochMs: number, size: BucketSize, timeZone: string): number {
  const offsetMs = offsetMinutes(timeZone, epochMs) * 60_000;
  const width = BUCKET_MS[size];
  return Math.floor((epochMs + offsetMs) / width) * width - offsetMs;
}
