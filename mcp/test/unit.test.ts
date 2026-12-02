import { describe, expect, test } from 'vitest';
import { ConfigError, DEFAULT_MAX_RESULT_CHARS, parseConfig } from '../src/config.js';
import {
  dateRanges,
  formatLocal,
  formatLocalClock,
  isCalendarDate,
  isoWeekLabel,
  localDayEndUtcMs,
  localMidnightUtcMs,
} from '../src/time.js';

describe('dates and time zones', () => {
  test('calendar dates', () => {
    expect(isCalendarDate('2024-02-29')).toBe(true);
    expect(isCalendarDate('2026-02-29')).toBe(false);
    expect(isCalendarDate('2026-04-31')).toBe(false);
    expect(isCalendarDate('2026-4-1')).toBe(false);
  });

  test('local midnight and day end across DST', () => {
    expect(new Date(localMidnightUtcMs('2026-05-14', 'Europe/Berlin')).toISOString()).toBe('2026-05-13T22:00:00.000Z');
    expect(new Date(localDayEndUtcMs('2026-03-29', 'Europe/Berlin')).toISOString()).toBe('2026-03-29T22:00:00.000Z');
    expect(new Date(localMidnightUtcMs('2026-03-29', 'Europe/Berlin')).toISOString()).toBe('2026-03-28T23:00:00.000Z');
    expect(new Date(localDayEndUtcMs('2026-11-01', 'America/New_York')).toISOString()).toBe('2026-11-02T05:00:00.000Z');
    expect(new Date(localDayEndUtcMs('2026-05-12', 'UTC')).toISOString()).toBe('2026-05-13T00:00:00.000Z');
  });

  test('timestamps keep the day offset', () => {
    expect(formatLocal('2026-05-14T16:30:00Z', 'Europe/Berlin')).toBe('2026-05-14T18:30:00+02:00');
    expect(formatLocal('2026-01-14T16:30:00Z', 'Europe/Berlin')).toBe('2026-01-14T17:30:00+01:00');
    expect(formatLocal('2026-05-14T16:30:00Z', 'UTC')).toBe('2026-05-14T16:30:00+00:00');
    expect(formatLocal('2026-05-14T16:30:00Z', 'Asia/Kolkata')).toBe('2026-05-14T22:00:00+05:30');
    expect(formatLocal(undefined, 'UTC')).toBeNull();
    expect(formatLocalClock('2026-05-13T21:20:00Z', 'Europe/Berlin')).toBe('23:20');
  });

  test('date ranges', () => {
    expect(dateRanges([])).toEqual([]);
    expect(dateRanges(['2026-05-08'])).toEqual([['2026-05-08', '2026-05-08']]);
    expect(dateRanges(['2026-02-27', '2026-02-28', '2026-03-01', '2026-03-03'])).toEqual([
      ['2026-02-27', '2026-03-01'],
      ['2026-03-03', '2026-03-03'],
    ]);
    expect(dateRanges(['2025-12-30', '2025-12-31', '2026-01-01', '2026-01-03'])).toEqual([
      ['2025-12-30', '2026-01-01'],
      ['2026-01-03', '2026-01-03'],
    ]);
    expect(dateRanges(['2024-02-28', '2024-02-29', '2024-03-01'])).toEqual([['2024-02-28', '2024-03-01']]);
    expect(dateRanges(['2024-02-28', '2024-03-01'])).toEqual([
      ['2024-02-28', '2024-02-28'],
      ['2024-03-01', '2024-03-01'],
    ]);
  });

  test('ISO weeks', () => {
    expect(isoWeekLabel('2026-05-04')).toBe('2026-W19');
    expect(isoWeekLabel('2026-05-03')).toBe('2026-W18');
    expect(isoWeekLabel('2027-01-01')).toBe('2026-W53');
    expect(isoWeekLabel('2024-12-30')).toBe('2025-W01');
  });
});

describe('config', () => {
  test('path from env or flag', () => {
    expect(parseConfig([], { PULSECOMMIT_PATH: '/data' })).toEqual({ mode: 'serve', path: '/data', subdir: undefined, maxResultChars: DEFAULT_MAX_RESULT_CHARS });
    expect(parseConfig(['--path', '/a', '--subdir=health', '--check'], {})).toEqual({ mode: 'check', path: '/a', subdir: 'health', maxResultChars: DEFAULT_MAX_RESULT_CHARS });
    expect(parseConfig([], { PULSECOMMIT_PATH: '/a', PULSECOMMIT_MAX_RESULT_CHARS: '20000' })).toMatchObject({ maxResultChars: 20000 });
  });

  test('GitHub repository, token from the environment, ref and subfolder', () => {
    expect(
      parseConfig(['--github-ref', 'main', '--subdir', 'health'], { PULSECOMMIT_GITHUB_REPO: 'o/r', PULSECOMMIT_GITHUB_TOKEN: 'tok' }),
    ).toEqual({ mode: 'serve', github: { repo: 'o/r', token: 'tok', ref: 'main' }, subdir: 'health', maxResultChars: DEFAULT_MAX_RESULT_CHARS });
    expect(parseConfig(['--check'], { PULSECOMMIT_GITHUB_REPO: 'o/r', PULSECOMMIT_GITHUB_TOKEN: 'tok' })).toMatchObject({
      mode: 'check',
      github: { repo: 'o/r', token: 'tok', ref: undefined },
    });
  });

  test('help and version need no source', () => {
    expect(parseConfig(['--help'], {})).toEqual({ mode: 'help' });
    expect(parseConfig(['--version'], {})).toEqual({ mode: 'version' });
  });

  test('no source, both sources, GitHub only, bad budget and unknown flags fail', () => {
    expect(() => parseConfig([], {})).toThrow(ConfigError);
    expect(() => parseConfig([], { PULSECOMMIT_PATH: '  ' })).toThrow(/No export source/);
    expect(() => parseConfig([], { PULSECOMMIT_PATH: '/a', PULSECOMMIT_GITHUB_REPO: 'o/r' })).toThrow(/Both/);
    expect(() => parseConfig(['--github-repo', 'o/r'], {})).toThrow(/PULSECOMMIT_GITHUB_TOKEN is empty/);
    expect(() => parseConfig([], { PULSECOMMIT_GITHUB_REPO: 'https://github.com/o/r', PULSECOMMIT_GITHUB_TOKEN: 't' })).toThrow(/owner\/repo/);
    expect(() => parseConfig([], { PULSECOMMIT_GITHUB_REPO: 'o/r', PULSECOMMIT_GITHUB_TOKEN: 't', PULSECOMMIT_GITHUB_REF: '../main' })).toThrow(/branch or tag/);
    expect(() => parseConfig(['--github-token', 't'], { PULSECOMMIT_GITHUB_REPO: 'o/r' })).toThrow(/never from a flag/);
    expect(() => parseConfig([], { PULSECOMMIT_PATH: '/a', PULSECOMMIT_MAX_RESULT_CHARS: 'lots' })).toThrow(/MAX_RESULT_CHARS/);
    expect(() => parseConfig(['--routes', 'on'], { PULSECOMMIT_PATH: '/a' })).toThrow(/Unknown option "--routes"/);
    expect(() => parseConfig(['--secret=abc123'], { PULSECOMMIT_PATH: '/a' })).toThrow(/^Unknown option "--secret"\. Run/);
    expect(() => parseConfig(['ghp_positional'], { PULSECOMMIT_PATH: '/a' })).toThrow(/^Unexpected positional argument\. Run/);
    expect(() => parseConfig(['-tSECRET'], { PULSECOMMIT_PATH: '/a' })).toThrow(/^Unknown option "-t"\. Run/);
    expect(() => parseConfig(['-tSECRET'], { PULSECOMMIT_PATH: '/a' })).not.toThrow(/SECRET/);
    expect(() => parseConfig(['--path'], {})).toThrow(/needs a value/);
  });
});
