import { createClient } from 'npm:@supabase/supabase-js@2.87.3';
import { importPKCS8, SignJWT } from 'npm:jose@6.1.3';
import { pushPayload, type PushTarget } from './payload.ts';

const headers = { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization,apikey,content-type,x-client-info' };
const respond = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers });
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
let cached: { token: string; expires: number } | undefined;
async function boundedBody(request: Request, limit = 1500000) {
  const reader = request.body?.getReader();
  if (!reader) return '';
  const chunks: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) { await reader.cancel(); throw new RangeError('Request too large'); }
    chunks.push(value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  return new TextDecoder().decode(bytes);
}
async function accessToken(account: { client_email: string; private_key: string }) {
  if (cached && cached.expires > Date.now() + 60000) return cached.token;
  const assertion = await new SignJWT({ scope: 'https://www.googleapis.com/auth/firebase.messaging' })
    .setProtectedHeader({ alg: 'RS256' }).setIssuer(account.client_email)
    .setAudience('https://oauth2.googleapis.com/token').setIssuedAt().setExpirationTime('1h')
    .sign(await importPKCS8(account.private_key, 'RS256'));
  const response = await fetch('https://oauth2.googleapis.com/token', { method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion }),
    signal: AbortSignal.timeout(10000) });
  if (!response.ok) throw new Error('Provider authentication failed');
  const result = await response.json();
  if (typeof result.access_token !== 'string') throw new Error('Provider authentication failed');
  cached = { token: result.access_token, expires: Date.now() + Math.min(Number(result.expires_in) || 3600, 3600) * 1000 };
  return cached.token;
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers });
  if (request.method !== 'POST') return respond(405, { error: 'POST required' });
  try {
    const url = Deno.env.get('SUPABASE_URL');
    const anon = Deno.env.get('SUPABASE_ANON_KEY');
    const secret = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    const serviceAccount = Deno.env.get('FCM_SERVICE_ACCOUNT_JSON');
    if (!url || !anon || !secret || !serviceAccount) return respond(503, { error: 'Push delivery is not configured' });
    const authorization = request.headers.get('Authorization');
    if (!authorization?.startsWith('Bearer ')) return respond(401, { error: 'Sign in first' });
    const auth = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: user, error: authError } = await auth.auth.getUser(authorization.slice(7));
    if (authError || !user.user) return respond(401, { error: 'Invalid session' });
    let raw: string;
    try { raw = await boundedBody(request); }
    catch (error) {
      if (error instanceof RangeError) return respond(413, { error: 'Request too large' });
      throw error;
    }
    let input;
    try { input = JSON.parse(raw); } catch { return respond(400, { error: 'Invalid JSON' }); }
    if (!input || typeof input !== 'object' || !uuid.test(input.room_id ?? '') || !uuid.test(input.message_id ?? '')) {
      return respond(400, { error: 'Invalid message reference' });
    }
    // Reject the former plaintext-preview protocol. Only opaque per-device
    // envelopes are accepted; room privacy and target selection stay in SQL.
    if ('server' in input || 'nickname' in input || 'text' in input) {
      return respond(400, { error: 'Encrypted notification envelopes required' });
    }
    const boxes = input.encrypted_previews ?? {};
    if (!boxes || typeof boxes !== 'object' || Array.isArray(boxes) || Object.keys(boxes).length > 500 ||
      Object.entries(boxes).some(([id, box]) => !uuid.test(id) || typeof box !== 'string' || box.length > 2800)) {
      return respond(400, { error: 'Invalid encrypted notification envelopes' });
    }
    const account = JSON.parse(serviceAccount);
    if (typeof account.project_id !== 'string' || !/^[a-z0-9-]+$/.test(account.project_id) ||
      typeof account.client_email !== 'string' || typeof account.private_key !== 'string') {
      return respond(503, { error: 'Invalid provider configuration' });
    }
    const admin = createClient(url, secret, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: targets, error } = await admin.rpc('claim_message_push', {
      p_sender_id: user.user.id, p_room_id: input.room_id, p_message_id: input.message_id,
    });
    if (error) return respond(error.code === '42501' ? 403 : error.code === '54000' ? 429 : 503,
      { error: error.code === '42501' ? 'Active verified membership required' : error.code === '54000' ? 'Rate limit reached' : 'Push registration is unavailable' });
    if (!Array.isArray(targets) || targets.length === 0) return respond(200, { accepted: true });
    const bearer = await accessToken(account);
    // Bounded parallelism avoids fan-out exhausting the Edge worker.
    for (let offset = 0; offset < targets.length; offset += 10) {
      await Promise.allSettled((targets as PushTarget[]).slice(offset, offset + 10).map(async (target) => {
        const preview = target.private_room ? undefined : boxes[target.device_id];
        const response = await fetch(`https://fcm.googleapis.com/v1/projects/${account.project_id}/messages:send`, {
          method: 'POST', headers: { Authorization: `Bearer ${bearer}`, 'Content-Type': 'application/json' },
          body: JSON.stringify(pushPayload(target, input.message_id, preview)), signal: AbortSignal.timeout(10000),
        });
        if (response.status === 404) {
          const failure = await response.json().catch(() => ({}));
          if (failure.error?.details?.some((detail: { errorCode?: string }) => detail.errorCode === 'UNREGISTERED')) {
            await admin.from('push_devices').delete().eq('id', target.device_id).eq('token', target.device_token);
          }
        }
        // Never log payloads, tokens, user identities, or provider error bodies.
      }));
    }
    return respond(200, { accepted: true });
  } catch {
    return respond(503, { error: 'Push delivery is temporarily unavailable' });
  }
});
