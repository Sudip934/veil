const headers = {
  'Content-Type': 'application/json',
  'Cache-Control': 'no-store',
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization,apikey,content-type,x-client-info',
};
const respond = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers });

export interface SeedUser {
  id: string;
  isAnonymous: boolean;
  email: string | null;
  method?: string;
}

export interface SeedAccountBackend {
  protocolReady(): Promise<boolean>;
  create(email: string, password: string): Promise<SeedUser | null>;
}

function canonicalSecret(value: unknown): value is string {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_-]{43}$/.test(value)) return false;
  try {
    const raw = atob(value.replaceAll('-', '+').replaceAll('_', '/') + '=');
    return raw.length === 32 &&
      btoa(raw).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '') === value;
  } catch { return false; }
}

export function parseCredentials(input: unknown): { accountId: string; password: string } | null {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return null;
  const value = input as Record<string, unknown>;
  // Reject unknown fields so no raw phrase or personal info can ever be accepted.
  if (Object.keys(value).sort().join(',') !== 'account_id,password' ||
    typeof value.account_id !== 'string' || !value.account_id.startsWith('v1.') ||
    typeof value.password !== 'string' || !value.password.startsWith('Veil1!') ||
    !/^[a-z2-7]{51}[aq]$/.test(value.account_id.slice(3)) ||
    !canonicalSecret(value.password.slice(6))) return null;
  return { accountId: value.account_id, password: value.password };
}

async function readBody(request: Request): Promise<unknown> {
  const reader = request.body?.getReader();
  if (!reader) throw new SyntaxError();
  const chunks: Uint8Array[] = [];
  let length = 0;
  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    length += value.byteLength;
    if (length > 1024) { await reader.cancel(); throw new RangeError(); }
    chunks.push(value);
  }
  const bytes = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
}

export function seedAccountHandler(backend: SeedAccountBackend | null) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') return new Response('ok', { headers });
    if (request.method !== 'POST') return respond(405, { error: 'POST required' });
    if (!backend) return respond(503, { error: 'Phrase sign up is not configured' });
    try {
      let input: unknown;
      try { input = await readBody(request); }
      catch (error) {
        return respond(error instanceof RangeError ? 413 : 400, { error: 'Invalid request' });
      }
      const credentials = parseCredentials(input);
      if (!credentials) return respond(400, { error: 'Invalid account credentials' });
      if (!await backend.protocolReady()) {
        return respond(503, { error: 'Apply the seed account migration first' });
      }
      const email = `${credentials.accountId}@seed.veil.invalid`;
      const created = await backend.create(email, credentials.password);
      if (!created || created.email !== email ||
        created.isAnonymous || created.method !== 'phrase') {
        // Never expose provider error bodies, addresses, or password material.
        return respond(409, { error: 'Unable to create this account. Try signing in.' });
      }
      return respond(200, { created: true, user_id: created.id });
    } catch {
      return respond(503, { error: 'Phrase sign up is temporarily unavailable' });
    }
  };
}
