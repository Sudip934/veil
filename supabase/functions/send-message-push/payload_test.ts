import { pushPayload, type PushTarget } from './payload.ts';
const target: PushTarget = { device_id: 'device', device_token: 'fid', new_count: 3,
  private_room: true, allow_preview: true, lock_enabled: false };
const box = JSON.stringify({ p: 'opaque-base64-ciphertext', sig: 'opaque-signature' });
function assert(value: unknown, message: string) { if (!value) throw new Error(message); }
Deno.test('private database flag discards even a supplied encrypted preview', () => {
  const payload = pushPayload(target, 'message-id', box);
  assert(!JSON.stringify(payload).includes(box), 'Private room must discard previews');
  assert(payload.message.notification?.title === 'Veil', 'Generic title required');
  assert(payload.message.notification?.body === 'You have 3 new messages.', 'Count required');
  assert(payload.message.data.private === 'true' && !payload.message.data.preview, 'No private preview data');
});
Deno.test('public opted-in previews remain opaque and decrypt on the device only', () => {
  const payload = pushPayload({ ...target, private_room: false }, 'id', box);
  assert(payload.message.data.preview === box, 'Ciphertext must be forwarded unchanged');
  assert(!payload.message.notification, 'Android preview must use local decryption, not OS plaintext');
  assert(payload.message.apns.payload.aps.alert.title === 'Veil', 'Apple fallback must be generic');
  assert(payload.message.apns.payload.aps['mutable-content'] === 1, 'Apple extension must be invoked');
});
Deno.test('app lock and preview opt-out independently discard public ciphertext', () => {
  for (const options of [{ lock_enabled: true }, { allow_preview: false }]) {
    const payload = pushPayload({ ...target, private_room: false, new_count: 1, ...options }, 'id', box);
    assert(payload.message.notification?.body === 'You have 1 new message.', 'Privacy setting must win');
    assert(!payload.message.data.preview, 'Suppressed ciphertext must not reach device');
  }
});
Deno.test('missing authenticated preview degrades safely to count only', () => {
  const payload = pushPayload({ ...target, private_room: false }, 'id');
  assert(payload.message.data.private === 'true', 'Unknown key must use private fallback');
  assert(payload.message.fid === target.device_token, 'Current FID API is required');
  assert(!('room_id' in payload.message.data), 'Generic alert must not disclose room identifier');
});
