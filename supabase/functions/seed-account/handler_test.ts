import { parseCredentials, seedAccountHandler, type SeedAccountBackend, type SeedUser } from './handler.ts';

function assert(condition: unknown, message = 'Assertion failed'): asserts condition {
  if (!condition) throw new Error(message);
}
const uid = '00000000-0000-4000-8000-000000000101';
const valid = {
  account_id: `v1.${'a'.repeat(52)}`,
  password: `Veil1!${'A'.repeat(43)}`,
};

function fixture() {
  let user: SeedUser | null = { id: uid, email: null, isAnonymous: true };
  let ready = true;
  const calls: string[] = [];
  let enrolled: { id: string; email: string; password: string } | null = null;
  const backend: SeedAccountBackend = {
    async getUser(token) { calls.push(`auth:${token}`); return user; },
    async protocolReady() { calls.push('ready'); return ready; },
    async upgrade(id, email, password) {
      calls.push('upgrade');
      enrolled = { id, email, password };
      return { id, email, isAnonymous: false, method: 'phrase' };
    },
  };
  return {
    handler: seedAccountHandler(backend), backend, calls,
    setUser(value: SeedUser | null) { user = value; },
    setReady(value: boolean) { ready = value; },
    get enrolled() { return enrolled; },
  };
}

function request(body: unknown = valid, authorization: string | null = 'Bearer verified-test-session') {
  const headers: Record<string, string> = { 'Content-Type': 'application/json' };
  if (authorization) headers.Authorization = authorization;
  return new Request('https://project.invalid/functions/v1/seed-account', {
    method: 'POST', headers, body: JSON.stringify(body),
  });
}

Deno.test('requires Auth.getUser validation before any privileged work', async () => {
  const f = fixture();
  assert((await f.handler(request(valid, null))).status === 401);
  assert(f.calls.length === 0);
  f.setUser(null);
  assert((await f.handler(request())).status === 401);
  assert(f.calls.join(',') === 'auth:verified-test-session');
});

Deno.test('only upgrades anonymous accounts, never another email or phrase account', async () => {
  for (const user of [
    { id: uid, isAnonymous: false, email: 'person@example.com' },
    { id: uid, isAnonymous: false, email: `${valid.account_id}@seed.veil.invalid`, method: 'phrase' },
    { id: uid, isAnonymous: true, email: 'existing@example.com' },
  ]) {
    const f = fixture(); f.setUser(user);
    assert((await f.handler(request())).status === 409);
    assert(f.calls.length === 1 && f.enrolled === null);
  }
});

Deno.test('rejects phrase, name, alternate address, UID and malformed credentials', async () => {
  for (const body of [
    { ...valid, phrase: 'never accept a raw phrase' },
    { ...valid, nickname: 'never upload a display name' },
    { ...valid, email: 'victim@example.com' },
    { ...valid, user_id: 'another-user' },
    { ...valid, account_id: `v1.${'A'.repeat(52)}` },
    { ...valid, account_id: `v1.${'a'.repeat(51)}b` },
    { ...valid, password: `Veil1!${'B'.repeat(43)}` },
    { ...valid, password: 'password123' },
    [], null,
  ]) {
    const f = fixture();
    assert(parseCredentials(body) === null);
    assert((await f.handler(request(body))).status === 400);
    assert(f.enrolled === null && f.calls.length === 1);
  }
});

Deno.test('requires the immutable credential migration before enrollment', async () => {
  const f = fixture(); f.setReady(false);
  assert((await f.handler(request())).status === 503);
  assert(f.calls.join(',') === 'auth:verified-test-session,ready');
  assert(f.enrolled === null);
});

Deno.test('preserves verified anonymous UID and constructs only a reserved address', async () => {
  const f = fixture();
  const response = await f.handler(request());
  assert(response.status === 200);
  const result = await response.json();
  assert(result.created === true && result.user_id === uid);
  assert(f.enrolled?.id === uid);
  assert(f.enrolled?.email === `${valid.account_id}@seed.veil.invalid`);
  assert(f.enrolled?.password === valid.password);
  assert(response.headers.get('Cache-Control') === 'no-store');
  assert(!JSON.stringify(result).includes(valid.password));
  assert(!JSON.stringify(result).includes(valid.account_id));
});

Deno.test('bounds request bodies and hides provider errors', async () => {
  const f = fixture();
  assert((await f.handler(request({ ...valid, extra: 'a'.repeat(2048) }))).status === 413);
  assert(f.enrolled === null);
  f.backend.upgrade = async () => { throw new Error(`sensitive ${valid.password}`); };
  const response = await f.handler(request());
  assert(response.status === 503);
  assert(!(await response.text()).includes(valid.password));
});

Deno.test('rejects provider UID mismatch and duplicate conversion without exposing details', async () => {
  const f = fixture();
  f.backend.upgrade = async (_id, email) => ({ id: 'different-user', email, isAnonymous: false, method: 'phrase' });
  assert((await f.handler(request())).status === 409);
  f.backend.upgrade = async () => null;
  assert((await f.handler(request())).status === 409);
});
