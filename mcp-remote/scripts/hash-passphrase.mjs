import { pbkdf2Sync, randomBytes } from 'node:crypto';
import { createInterface } from 'node:readline/promises';

const ITERATIONS = 100_000;
const MIN_LENGTH = 24;

async function readPassphrase() {
  if (process.argv.includes('--generate')) {
    const generated = randomBytes(24).toString('base64url');
    console.error(`Generated passphrase (store it in a password manager, it is not shown again):\n${generated}\n`);
    return { passphrase: generated, kind: 'generated' };
  }
  let typed = '';
  if (!process.stdin.isTTY) {
    for await (const chunk of process.stdin) typed += chunk;
    typed = typed.replace(/\r?\n$/, '');
  } else {
    const rl = createInterface({ input: process.stdin, output: process.stderr });
    typed = await rl.question('Owner passphrase (input is visible): ');
    rl.close();
  }
  return { passphrase: typed, kind: `chosen-${[...typed].length}` };
}

const { passphrase, kind } = await readPassphrase();
if ([...passphrase].length < MIN_LENGTH) {
  console.error(`A chosen passphrase must be at least ${MIN_LENGTH} characters. Prefer --generate, which makes a random 32-character one.`);
  process.exit(1);
}
const salt = randomBytes(16);
const hash = pbkdf2Sync(passphrase.normalize('NFKC'), salt, ITERATIONS, 32, 'sha256');
console.log(`pbkdf2-sha256$${ITERATIONS}$${salt.toString('base64')}$${hash.toString('base64')}$${kind}`);
