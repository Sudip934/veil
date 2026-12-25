// Independent Node/OpenSSL verification of the Dart-generated synthetic wire
// fixture. Run: node tool/validate_push_preview_fixture.mjs
import assert from 'node:assert/strict';
import { createDecipheriv, createPrivateKey, createPublicKey, diffieHellman, hkdfSync, verify } from 'node:crypto';
import fs from 'node:fs/promises';

const fixture=JSON.parse(await fs.readFile('docs/fixtures/push_preview_v1.json','utf8'));
const wrapper=JSON.parse(fixture.outer);
const raw=Buffer.from(wrapper.p,'base64');
const box=JSON.parse(raw.toString('utf8'));
const sender=createPublicKey({format:'der',type:'spki',key:Buffer.concat([
  Buffer.from('302a300506032b6570032100','hex'),Buffer.from(fixture.sender_public_key,'base64'),
])});
assert.equal(verify(null,raw,sender,Buffer.from(wrapper.sig,'base64')),true,'raw envelope Ed25519 signature');
const privateKey=createPrivateKey({format:'der',type:'pkcs8',key:Buffer.concat([
  Buffer.from('302e020100300506032b656e04220420','hex'),Buffer.from(fixture.recipient_private_key,'base64'),
])});
assert.equal(createPublicKey(privateKey).export({format:'der',type:'spki'}).subarray(-32).toString('base64'),
  fixture.recipient_public_key,'recipient X25519 public-key derivation');
const ephemeral=createPublicKey({format:'der',type:'spki',key:Buffer.concat([
  Buffer.from('302a300506032b656e032100','hex'),Buffer.from(box.e,'base64'),
])});
const shared=diffieHellman({privateKey,publicKey:ephemeral});
const key=Buffer.from(hkdfSync('sha256',shared,Buffer.from(box.s,'base64'),Buffer.from('veil-push-preview-v1'),32));
const encrypted=Buffer.from(box.c,'base64');
const decipher=createDecipheriv('aes-256-gcm',key,Buffer.from(box.n,'base64'));
decipher.setAAD(Buffer.from(`veil-push-preview-v1:${box.message}:${box.device}`));
decipher.setAuthTag(encrypted.subarray(-16));
const clear=Buffer.concat([decipher.update(encrypted.subarray(0,-16)),decipher.final()]);
assert.deepEqual(JSON.parse(clear.toString('utf8')),fixture.preview,'AES-GCM/HKDF/X25519 cross-runtime preview');
const tampered=Buffer.from(raw);tampered[raw.length-3]^=1;
assert.equal(verify(null,tampered,sender,Buffer.from(wrapper.sig,'base64')),false,'signature rejects envelope mutation');
console.log('Independent Node/OpenSSL verification passed: X25519 public derivation + HKDF-SHA256 + AES-256-GCM decryption + Ed25519 signature/tamper rejection.');
