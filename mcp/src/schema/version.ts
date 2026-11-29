export const SUPPORTED_MAJOR = 1;
export const NEWEST_KNOWN_MINOR = 0;
export const SUPPORTED_SCHEMA = `${SUPPORTED_MAJOR}.x`;

export type VersionCheck =
  | { status: 'ok'; version: string; newerMinor: boolean }
  | { status: 'unsupported'; version: string }
  | { status: 'invalid'; reason: string };

export function checkSchemaVersion(value: unknown): VersionCheck {
  if (typeof value !== 'string') return { status: 'invalid', reason: 'schema_version is missing or not a string' };
  const match = /^(\d+)\.(\d+)$/.exec(value);
  if (!match) return { status: 'invalid', reason: `schema_version "${value}" is not MAJOR.MINOR` };
  const major = Number(match[1]);
  const minor = Number(match[2]);
  if (major !== SUPPORTED_MAJOR) return { status: 'unsupported', version: value };
  return { status: 'ok', version: value, newerMinor: minor > NEWEST_KNOWN_MINOR };
}

export function newerMinorWarning(date: string, version: string): string {
  return `${date}: schema_version ${version} is newer than ${SUPPORTED_MAJOR}.${NEWEST_KNOWN_MINOR}; fields this server does not know are ignored.`;
}
