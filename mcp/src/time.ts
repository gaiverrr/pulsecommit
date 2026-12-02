const DATE_PATTERN = /^(\d{4})-(\d{2})-(\d{2})$/;
const DAY_MS = 86_400_000;

export function isDateString(value: string): boolean {
  return DATE_PATTERN.test(value);
}

export function isCalendarDate(value: string): boolean {
  const match = DATE_PATTERN.exec(value);
  if (!match) return false;
  const [, y, m, d] = match;
  const ms = Date.UTC(Number(y), Number(m) - 1, Number(d));
  return new Date(ms).toISOString().slice(0, 10) === value;
}

export function dateToUtcMs(date: string): number {
  const [y, m, d] = date.split('-').map(Number) as [number, number, number];
  return Date.UTC(y, m - 1, d);
}

export function utcMsToDate(ms: number): string {
  return new Date(ms).toISOString().slice(0, 10);
}

export function addDays(date: string, days: number): string {
  return utcMsToDate(dateToUtcMs(date) + days * DAY_MS);
}

export function daysInclusive(start: string, end: string): number {
  return Math.round((dateToUtcMs(end) - dateToUtcMs(start)) / DAY_MS) + 1;
}

export function eachDate(start: string, end: string): string[] {
  const out: string[] = [];
  for (let ms = dateToUtcMs(start), last = dateToUtcMs(end); ms <= last; ms += DAY_MS) {
    out.push(utcMsToDate(ms));
  }
  return out;
}

const offsetFormatters = new Map<string, Intl.DateTimeFormat>();

function offsetFormatter(timeZone: string): Intl.DateTimeFormat {
  let formatter = offsetFormatters.get(timeZone);
  if (!formatter) {
    formatter = new Intl.DateTimeFormat('en-US', { timeZone, timeZoneName: 'longOffset' });
    offsetFormatters.set(timeZone, formatter);
  }
  return formatter;
}

export function isKnownTimeZone(timeZone: string): boolean {
  try {
    offsetFormatter(timeZone);
    return true;
  } catch {
    return false;
  }
}

export function offsetMinutes(timeZone: string, epochMs: number): number {
  const part = offsetFormatter(timeZone)
    .formatToParts(new Date(epochMs))
    .find((p) => p.type === 'timeZoneName')?.value;
  const match = part ? /GMT([+-])(\d{2}):(\d{2})/.exec(part) : null;
  if (!match) return 0;
  const [, sign, hh, mm] = match;
  const minutes = Number(hh) * 60 + Number(mm);
  return sign === '-' ? -minutes : minutes;
}

export function localMidnightUtcMs(date: string, timeZone: string): number {
  const wall = dateToUtcMs(date);
  let guess = wall - offsetMinutes(timeZone, wall) * 60_000;
  guess = wall - offsetMinutes(timeZone, guess) * 60_000;
  return guess;
}

export function localDayEndUtcMs(date: string, timeZone: string): number {
  return localMidnightUtcMs(addDays(date, 1), timeZone);
}

function pad(n: number): string {
  return String(n).padStart(2, '0');
}

export function parseInstant(value: unknown): number | undefined {
  if (typeof value !== 'string') return undefined;
  if (!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})$/.test(value)) return undefined;
  const ms = Date.parse(value);
  return Number.isNaN(ms) ? undefined : ms;
}

export function formatLocal(value: unknown, timeZone: string): string | null {
  const ms = parseInstant(value);
  if (ms === undefined) return null;
  const offset = offsetMinutes(timeZone, ms);
  const local = new Date(ms + offset * 60_000);
  const sign = offset < 0 ? '-' : '+';
  const abs = Math.abs(offset);
  return (
    `${local.toISOString().slice(0, 19)}` + `${sign}${pad(Math.floor(abs / 60))}:${pad(abs % 60)}`
  );
}

export function formatLocalClock(value: unknown, timeZone: string): string | null {
  const ms = parseInstant(value);
  if (ms === undefined) return null;
  const local = new Date(ms + offsetMinutes(timeZone, ms) * 60_000);
  return `${pad(local.getUTCHours())}:${pad(local.getUTCMinutes())}`;
}

export function isoWeekLabel(date: string): string {
  const ms = dateToUtcMs(date);
  const weekday = (new Date(ms).getUTCDay() + 6) % 7;
  const thursday = ms + (3 - weekday) * DAY_MS;
  const year = new Date(thursday).getUTCFullYear();
  const firstThursday = Date.UTC(year, 0, 1);
  const week = Math.floor((thursday - firstThursday) / (7 * DAY_MS)) + 1;
  return `${year}-W${pad(week)}`;
}

export function monthLabel(date: string): string {
  return date.slice(0, 7);
}

export function dateRanges(dates: string[]): [string, string][] {
  const ranges: [string, string][] = [];
  for (const date of dates) {
    const last = ranges[ranges.length - 1];
    if (last && addDays(last[1], 1) === date) last[1] = date;
    else ranges.push([date, date]);
  }
  return ranges;
}
