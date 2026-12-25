# Message notifications

Live alerts use the device notification APIs while Veil has a Realtime connection.
Optional closed-app alerts use Firebase Cloud Messaging (FCM), the
`send-message-push` Supabase Edge Function, and APNs on iOS. Missing Firebase
application identifiers leave remote push inactive; chat and local alerts still work.

## Privacy and authentication

**Neither private nor public message plaintext is sent to Supabase or the push
provider.** The function receives room/message UUIDs and, for eligible public
previews, opaque encrypted envelopes addressed to individual devices.

- Private rooms always use a count-only alert: `Veil` / `You have N new messages.`
  The database's immutable room privacy flag overrides any supplied envelope.
- Public previews use a separate device-only X25519 key pair. The sender derives
  an AES-256-GCM key with ephemeral X25519 and HKDF-SHA256, then encrypts the
  preview separately for each eligible recipient. MLS state is never copied to a
  background worker or notification extension.
- These dedicated notification envelopes do not have the MLS message ratchet's
  forward secrecy: compromise of a device's notification private key can expose
  recorded public-preview envelopes addressed to it. Actual chat messages retain
  their MLS guarantees. Turning off public previews avoids those separate snippets.
- Each notification public key has an Ed25519 proof over
  `veil-push-key-v1:<authUID>:<deviceUUID>:<previewPublicKeyBase64>`. A sender
  verifies this proof with the identity credential and requires that credential
  in the **actual MLS recipient set captured for the outgoing message's epoch**.
  Merely inserting a public key or active row in the database is insufficient.
- The sender also signs the complete encrypted envelope, including room, message,
  recipient device, ephemeral key, salt, nonce and ciphertext. Before decrypting,
  recipients verify that signature against an MLS credential cached from an
  authenticated live session. Unknown/stale membership and missing keys produce
  a generic count-only alert. First-contact room authentication retains the
  limitations described in `SECURITY.md`.
- Android decrypts data-only public alerts in a background Dart isolate and posts
  a local notification. iOS starts with a generic APNs alert; its Notification
  Service Extension authenticates/decrypts the envelope locally. No server-side
  decryption or plaintext notification template exists.
- Device-local PIN/privacy flags override previews, including when the process is
  closed or a cloud preference update has not arrived. Android reads secure lock
  configuration and preferences. The iOS extension uses the shared Keychain;
  absent, inaccessible, or unreadable privacy flags fail closed. Its app-lock flag
  is written before enabling the PIN. Previously delivered OS alerts cannot be
  recalled from another process, and all delivery remains best effort.
- Private/public mixed pending summaries remain generic until the app-open count
  reset. The UI clears stale local summaries after unlocking.
- The server validates active, verified membership and key bans for both sender
  and recipient. Leaving or banning prevents new push claims; an alert already
  handed to FCM/APNs cannot be recalled.
- FIDs/routing identifiers are readable only by their owning account and the Edge
  service role. Eligible public-room members can fetch signed notification public
  keys and pseudonymous account/device UUIDs; they cannot fetch another device's FID.
- Routing still exposes account/room/device UUIDs, FIDs, timing, counts, and public
  encryption keys to the operator/provider. This metadata is not anonymous.
- Counters track new alert attempts since the last app-open reset, not reliable
  unread counts or delivery receipts. UUIDs deduplicate attempts for seven days;
  each sender is limited to 60 new events per minute. Operational abuse limits
  remain necessary for anonymous accounts.
- Push does **not** add an encrypted offline inbox or replay missed Broadcast
  messages. A notification may arrive even though the corresponding live chat
  ciphertext was missed. Provider fan-out is best effort without a durable retry
  queue. Do not describe this as offline message synchronization.

## Cryptographic wire format

The signed public-preview wrapper is JSON `{p, sig}`: `p` is base64 of the exact
UTF-8 envelope JSON bytes, and `sig` is the sender's Ed25519 signature over those
decoded bytes. The envelope fields are:

```text
{v:1, room:UUID, message:UUID, device:UUID, sender:base64Ed25519PublicKey,
 e:base64EphemeralX25519PublicKey, s:base64Salt16, n:base64Nonce12,
 c:base64CiphertextWith16ByteGcmTagAppended}
```

HKDF's info is UTF-8 `veil-push-preview-v1`; its output is 32 bytes. AES-GCM AAD is
UTF-8 `veil-push-preview-v1:<messageUUID>:<deviceUUID>`. Decrypted JSON contains
`server` (up to 64 characters), `nickname` (32), and `text` (180).
The signature is verified before decryption. Envelope room/sender fields are
covered by that signature; the message/device fields must also match the outer
provider metadata. Synthetic interoperability fixtures contain no user keys.

## Backend deployment

Apply these migrations in order in the Supabase SQL Editor or authenticated CLI:

1. `20261126000000_rooms.sql`
2. `20261127000000_server_membership.sql`
3. `20261127010000_push_devices.sql`
4. `20261127020000_account_devices.sql`
5. `20261127030000_seed_accounts.sql`

The device-membership migration additionally binds a push recipient to its exact
active MLS device key. Account sign-in and phrase enrollment setup is documented
in `ACCOUNTS.md`; account changes disable local notification opt-in and clear
previous-device preview trust before switching profiles.

Create a Firebase project, register Android and iOS apps with ID `dev.veil.veil`,
and enable its FCM HTTP v1 API. Create a service account allowed to send FCM
messages. Save its complete JSON as a **Supabase Edge Function secret** named
`FCM_SERVICE_ACCOUNT_JSON`. Never put that JSON/private key, a Supabase service-role
key, or an APNs private key in Flutter configuration, source control, or logs.
Hosted Supabase supplies `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and
`SUPABASE_SERVICE_ROLE_KEY` to the Edge runtime.

```sh
supabase functions deploy send-message-push --project-ref YOUR_PROJECT_REF
```

The function's `verify_jwt = false` gateway setting is intentional: its handler
requires a Bearer session and calls Auth's `getUser(jwt)` before any service-role
operation. A publishable key alone cannot send an alert. Keep that explicit
validation. The RPC claim selects eligible devices; client-supplied recipient
IDs cannot add unauthorized recipients.

The function uses current FCM HTTP v1 `message.fid` targeting, short-lived OAuth
access tokens, pinned Supabase JS/JOSE dependencies, bounded fan-out and opaque
envelopes. It does not log payloads/tokens, nor return recipient identifiers or
counts to the sender. Unregistered provider identifiers are removed.

## Build configuration

Add these **public application identifiers** to ignored `config/dev.json`
alongside the existing Supabase configuration:

```json
{
  "FIREBASE_API_KEY": "YOUR_FIREBASE_PUBLIC_API_KEY",
  "FIREBASE_PROJECT_ID": "YOUR_FIREBASE_PROJECT_ID",
  "FIREBASE_MESSAGING_SENDER_ID": "YOUR_NUMERIC_SENDER_ID",
  "FIREBASE_ANDROID_APP_ID": "YOUR_ANDROID_FIREBASE_APP_ID",
  "FIREBASE_IOS_APP_ID": "YOUR_IOS_FIREBASE_APP_ID",
  "FIREBASE_IOS_BUNDLE_ID": "dev.veil.veil"
}
```

Build with `--dart-define-from-file=config/dev.json`. Firebase is initialized
explicitly in Dart. Android Gradle also emits native Firebase resources for a
cold/background process, so a checked-in `google-services.json` is unnecessary.
Auto-init and Analytics collection are disabled by default. Notification opt-in
registers the installation only after OS permission; opt-out removes server
routing and unregisters with FCM. Identifier changes and app resumes retry
registration. The current Flutter Firebase SDK uses `register/onRegistered` and
`unregister/onUnregistered`, with FID targeting enabled in the Android manifest.

Minimum supported versions for these SDKs are Android 7/API 24 and iOS 15.
Root application and extension deployment settings follow those minimums.

## Apple setup

On macOS, open `ios/Runner.xcworkspace`, select the Apple team and enable Push
Notifications for the `dev.veil.veil` app ID/signing profile. The project includes
the APNs entitlement, remote-notification background mode, shared notification
Keychain access, and Notification Service Extension. Provision **both** app and
extension with the same permitted Keychain group. Debug uses the development APNs
environment; Release/Profile use production.

Upload your APNs authentication key, key ID and team ID to Firebase's iOS Cloud
Messaging settings. Keep Firebase method swizzling enabled. The UIScene app
delegate configures Firebase's notification-center delegate before launch ends,
then registers Flutter plugins with its implicit engine.

Apple enrollment/signing, the APNs key, Firebase identifiers and provider secret
have not been supplied here. Native iOS linking and real APNs/extension delivery
still require macOS/Xcode verification. If extension execution, membership trust,
key access or decryption fails, the OS shows the generic original alert.

## Verification

```sh
npx deno check supabase/functions/send-message-push/index.ts
npx deno test supabase/functions/send-message-push/payload_test.ts
node tool/validate_membership_sql.mjs
flutter test test/push_preview_crypto_test.dart
supabase test db
```

The PostgreSQL WASM runner supplies mock auth/realtime schemas and invoker
assertions. It supplements Supabase pgTAP; it does not validate hosted deployment
or live FCM/APNs delivery. Dedicated synthetic fixtures test Dart/native crypto
interoperability without user identities.

After deployment/provider setup, test two visible devices: public encrypted
previews, private count-only alerts, unknown or substituted notification keys,
new/removed MLS members, duplicate IDs, app lock enabled while offline, notification
opt-out, token/FID rotation, and left/banned users. Test foreground, background,
terminated and OS force-stop separately; an OS may suppress alerts after a
force-stop or swipe-away until the application is opened again.

Primary references: [Firebase Flutter setup](https://firebase.google.com/docs/flutter/setup),
[FCM Flutter setup](https://firebase.google.com/docs/cloud-messaging/flutter/get-started),
[Flutter message lifecycle](https://firebase.google.com/docs/cloud-messaging/flutter/receive-messages),
[FCM HTTP v1 API](https://firebase.google.com/docs/reference/fcm/rest/v1/projects.messages),
[Supabase Edge authentication](https://supabase.com/docs/guides/functions/auth).
