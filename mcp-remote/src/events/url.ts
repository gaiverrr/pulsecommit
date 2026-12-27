export type CallbackUrlCheck = { ok: true; href: string } | { ok: false; reason: string };

const BLOCKED_SUFFIXES = ['.localhost', '.local', '.internal', '.lan', '.home.arpa', '.localdomain'];

const BLOCKED_V4: [number, number][] = [
  [0x00000000, 8],
  [0x0a000000, 8],
  [0x64400000, 10],
  [0x7f000000, 8],
  [0xa9fe0000, 16],
  [0xac100000, 12],
  [0xc0000000, 24],
  [0xc0000200, 24],
  [0xc0586300, 24],
  [0xc0a80000, 16],
  [0xc6120000, 15],
  [0xc6336400, 24],
  [0xcb007100, 24],
  [0xe0000000, 3],
];

function parseV4(host: string): number | undefined {
  const match = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(host);
  if (!match) return undefined;
  const octets = match.slice(1).map(Number);
  if (octets.some((octet) => octet > 255)) return undefined;
  return (((octets[0] as number) << 24) | ((octets[1] as number) << 16) | ((octets[2] as number) << 8) | (octets[3] as number)) >>> 0;
}

function publicV4(address: number): boolean {
  return !BLOCKED_V4.some(([base, bits]) => address >>> (32 - bits) === base >>> (32 - bits));
}

function parseV6(host: string): number[] | undefined {
  let text = host;
  const tail = /^(.*:)(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})$/.exec(text);
  if (tail) {
    const v4 = parseV4(tail[2] as string);
    if (v4 === undefined) return undefined;
    text = `${tail[1]}${(v4 >>> 16).toString(16)}:${(v4 & 0xffff).toString(16)}`;
  }
  const halves = text.split('::');
  if (halves.length > 2) return undefined;
  const head = halves[0] === '' ? [] : (halves[0] as string).split(':');
  const rest = halves.length === 2 && halves[1] !== '' ? (halves[1] as string).split(':') : [];
  if (halves.length === 1 && head.length !== 8) return undefined;
  if (head.length + rest.length > 8) return undefined;
  const groups = [...head, ...new Array<string>(8 - head.length - rest.length).fill('0'), ...rest];
  if (groups.some((group) => !/^[0-9a-f]{1,4}$/i.test(group))) return undefined;
  return groups.map((group) => parseInt(group, 16));
}

function publicV6(groups: number[]): boolean {
  const [a, b] = groups as [number, number, ...number[]];
  if ((a & 0xe000) !== 0x2000) return false;
  if (a === 0x2001 && b < 0x0200) return false;
  if (a === 0x2001 && b === 0x0db8) return false;
  if (a === 0x2002) return false;
  if (a === 0x3fff && b < 0x1000) return false;
  return true;
}

export function checkCallbackUrl(raw: unknown): CallbackUrlCheck {
  if (typeof raw !== 'string' || raw.length === 0 || raw.length > 2048) return { ok: false, reason: 'invalid_url' };
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return { ok: false, reason: 'invalid_url' };
  }
  if (url.protocol !== 'https:') return { ok: false, reason: 'https_required' };
  if (url.username !== '' || url.password !== '') return { ok: false, reason: 'credentials_not_allowed' };
  if (url.hash !== '' || raw.includes('#')) return { ok: false, reason: 'fragment_not_allowed' };
  const host = url.hostname.toLowerCase().replace(/\.$/, '');
  if (host === '') return { ok: false, reason: 'invalid_url' };
  if (host.startsWith('[')) {
    const groups = parseV6(host.slice(1, -1));
    if (!groups || !publicV6(groups)) return { ok: false, reason: 'private_address' };
    return { ok: true, href: url.href };
  }
  const v4 = parseV4(host);
  if (v4 !== undefined) return publicV4(v4) ? { ok: true, href: url.href } : { ok: false, reason: 'private_address' };
  if (/^[0-9.]+$/.test(host) || /^0x/i.test(host)) return { ok: false, reason: 'private_address' };
  if (host === 'localhost' || !host.includes('.') || BLOCKED_SUFFIXES.some((suffix) => host.endsWith(suffix))) {
    return { ok: false, reason: 'private_address' };
  }
  return { ok: true, href: url.href };
}
