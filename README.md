# Veil

An Android/iOS Flutter MVP with email/password or 24-word phrase accounts, local Ed25519
identities, OpenMLS group encryption in Rust, Broadcast delivery, Presence, and a
SQLCipher-backed Drift cache. No email, phone number or account name is requested.
Display nicknames are stored locally and inside encrypted MLS messages/member
profiles. Optional public push previews use per-device encrypted, signed envelopes
that are opened on the recipient device. Private alerts contain counts only.

Read [the security model](docs/SECURITY.md) before deploying. This is reviewable MVP
source, not an audited production messenger. Email accounts are identifiable;
phrase accounts do not hide network metadata. Public discovery names are public,
password verifiers allow offline guessing, and automatic public-room admission can
admit the operator acting as a client. No sub-50 ms latency guarantee is made.

## Phase 1: Supabase SQL and RLS

Apply the migrations in filename order to a fresh Supabase project with the SQL
editor or your migration workflow. If the original rooms migration is already
applied, apply only the remaining migrations:

- [Room discovery](supabase/migrations/20261126000000_rooms.sql)
- [Membership and moderation](supabase/migrations/20261127000000_server_membership.sql)
- [Optional push routing](supabase/migrations/20261127010000_push_devices.sql)
- [Separate account devices](supabase/migrations/20261127020000_account_devices.sql)
- [Phrase-account guard](supabase/migrations/20261127030000_seed_accounts.sql)

The original migration creates the
requested rooms columns plus creator ownership, room salt, public discovery key,
and founder public signing key. PostgreSQL never stores messages or MLS secrets.

1. Enable Email sign-ups/confirmation, Anonymous Sign-Ins and manual identity linking;
   configure email delivery and the in-app verification templates. Keep abuse rate limits enabled.
2. In Realtime settings disable **Allow public access**. All app channels use
   authenticated `private: true`, even for publicly joinable rooms.
3. Copy `config/dev.example.json` to ignored `config/dev.json`. Fill in your hosted
   HTTPS project URL and public publishable/anon key. Never use a service-role key.

Follow [account setup](docs/ACCOUNTS.md) to deploy `seed-account` and configure
email verification. New installations choose an account before choosing a local
name. Existing anonymous device profiles can create a sign-in without changing
their UID. Email accounts support multiple devices; each device keeps separate
encryption keys and history. Phrase accounts have no reset, and the phrase does
not back up chat history or founder keys.

Local Supabase development requires the Supabase CLI and Docker:

```sh
supabase start
supabase db reset
supabase test db
```

[pgTAP tests](supabase/tests/database/rooms_test.sql) cover discovery, anonymous
ownership, immutable creator identity, verifier checks and Realtime authorization.
Broadcast/Presence require no rooms publication or message insertion trigger.
Hosted Auth/Realtime dashboard settings cannot be enabled by the SQL migration.
Membership registration now fails closed until its migration is installed.
The additional membership and push tests cover ownership, signed-registration
binding, private admission, ban/remove/unban/leave, token isolation and notification
authorization. A supplementary PostgreSQL WASM runner is available as
`node tool/validate_membership_sql.mjs`; its fixture is not hosted Supabase.

## Phase 2: Cargo and Rust crypto

[Cargo.toml](rust/Cargo.toml) pins OpenMLS 0.9.2 and FRB 2.13.0.
[api.rs](rust/src/api.rs) implements real identities, credentials, single-use
KeyPackages, group creation, encryption/decryption, Welcome, Commit, rotation,
sender authentication, password derivation and metadata/relay AEAD.

The generated flutter_rust_bridge entrypoint is one asynchronous `crypto_call`
String-to-String function. Bounded JSON uses strict Base64 for binary values; the
named MLS crypto operations remain entirely in Rust. Dart handles independent
PIN hashing and notification envelopes without reimplementing the MLS ratchet
or exposing complex provider types through FFI.
`identity` and `group_state` responses are secrets: NEVER send them to Supabase.
The `group_info` response is public MLS GroupInfo and is a different object.

Use Flutter >=3.44 (Dart >=3.12) and Rust >=1.91. The installed validation
host has Flutter 3.44.9 / Dart 3.12.2. Keep Cargo.lock and pubspec.lock.

```sh
flutter pub get
cargo test --manifest-path rust/Cargo.toml --locked

# Only needed when changing/regenerating the Rust bridge API:
cargo install cargo-expand --locked
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
flutter_rust_bridge_codegen generate
```

Private-room keys use Argon2id v1.3 (64 MiB, 3 passes, 1 lane) plus independently
labeled HKDF-SHA256 expansions. Only the auth key goes to the verifier RPC. The
room secret stays on-device. ChaCha20-Poly1305 uses fresh nonces and room-bound AAD.

[Native plugin integration](rust_builder/README.md) vendors CargoKit and packages
Rust automatically in Android/iOS Flutter builds. Android needs SDK/NDK and JDK;
iOS needs macOS, Xcode, CocoaPods, Rust and your signing team. No runtime Rust
installation is made on a device. Web and desktop are not supported by this MVP.

## Phase 3: Dart services and protocol

- [Realtime service](lib/services/realtime_chat_service.dart): room-specific
  Broadcast (`ack:false`, `self:false`) and Presence with serialized MLS operations.
- [App service](lib/services/app_service.dart): secure first boot, account-scoped Auth,
  discovery, private password checks, encryption and local trust anchors.
- [Local store](lib/services/local_store.dart): native Drift transactions over
  SQLCipher. Refuses ordinary SQLite; the random cache key stays in secure storage.
- [Providers](lib/providers.dart): Riverpod lifecycle, room query and live streams.

The creator serializes admissions and rotation to avoid competing commits. New and
returning devices need the creator online. Rejoining uses a fresh KeyPackage and
replaces the old leaf. Signed join requests and persisted consumed-package journals
prevent captured requests from forcing replacement admissions. The MVP caps groups
at 100 members and 256 lifetime admissions per room to bound state; it never evicts
replay protection silently. Reaching the limit requires a new room.

The initial GroupInfo in discovery is informational epoch-0 public state, not an
authoritative current snapshot or a means of joining. Every relay envelope is AEAD
wrapped, and founder signatures authenticate admission, commit and epoch heartbeat
messages. MLS credentials authenticate message senders; display nicknames are not
verified identities. Presence carries public pseudonyms only and is displayed as
unverified relay connections, not an authenticated group-member count.

Every changed ratchet snapshot is committed locally before transmission; this
crash-safety step has a latency cost. Received plaintext flows through Riverpod to
the UI and the encrypted cache. Periodic founder updates inject new key entropy.
Missing commits/reconnects require re-admission; no client silently resets MLS state.

Broadcast is best effort: no delivery receipts, durable inbox, server-side chat
history or offline sync. The last 500 local history entries are loaded per room.
Messages sent while offline are not downloaded. First-contact active-backend
identity attacks require a separately trusted fingerprint channel to prevent.

## Phase 4: Flutter screens and running

[app.dart](lib/app.dart) applies the shared Veil design system: custom monochrome
controls, OLED-black and white modes, bundled Manrope typography and Phosphor.
Appearance follows the device's light/dark mode in real time, with no separate
theme selector. The server browser opens Settings with Account, App Lock (six masked dots,
an on-screen number pad and optional Face ID/fingerprint) and Notifications pages.
[Screens](lib/screens/) implement secure boot, local nickname onboarding, room
browser/search/creation, password unlock and live chat with sender-key inspection.
Controls are compact and custom, with borderless Phosphor icon buttons. Sending
shows a pending bubble immediately and keeps the composer usable while secure
storage and network work continue. Pending and unconfirmed are never represented
as delivered. Server settings let the owner edit details, inspect members, remove,
ban or unban devices, and delete the server. Other users can leave.

PIN verifiers use a random salt and PBKDF2-HMAC-SHA256 (600,000 iterations) in a
separate isolate, secure storage and persisted attempt throttling. There is no
PIN recovery mechanism. The lock gate protects UI access; the existing SQLCipher
cache retains its separate device-stored encryption key.
PIN setup advances to the next step after six digits; only the final confirmation
requires a button press.

Private alerts show a message count only. Public previews are optional. Local
alerts need OS permission and a live connection; closed-app push additionally
requires Firebase app identifiers, the Edge Function and server-side provider
credentials. Follow [notification setup](docs/NOTIFICATIONS.md). Those credentials
are not supplied by a Supabase publishable key, and must never be embedded in the
application. A push alert is not an offline message inbox.
Native navigation, editing, scrolling and safe areas remain platform appropriate.
See [the interface conventions](docs/DESIGN.md). No fake chat data is used.

```sh
flutter run --dart-define-from-file=config/dev.json
flutter analyze
flutter test
flutter build apk --debug --target-platform android-arm64,android-x64 --dart-define-from-file=config/dev.json
```

Android backup is disabled. iOS uses device-bound Keychain accessibility with the
Runner entitlements. Configure your own release signing; never distribute a build
using development signing. Cleartext Android traffic is disabled, so use hosted
HTTPS for physical devices or explicitly configured debug-only local networking.

Validate a deployment with two clean devices: create a private room on A, reject a
wrong password on B, join B while A is online, send both ways, add a third device,
rotate keys, then restart B and rejoin. Inspect database and wire payloads for
ciphertext only. Stop the founder and verify new joins wait. Disconnect a peer
across a key update and verify it must rejoin. Check the cache fails to open with
ordinary SQLite or a wrong SQLCipher key. These tests need your Supabase project;
local unit/widget tests do not prove deployed two-device delivery or iOS linking.

## Verification

Implementation checks have passed for Rust tests, Flutter analysis, Flutter
unit/widget tests, the real generated Dart-to-Rust bridge on Windows, an Android
debug APK build, and the Android native smoke test on a local **Pixel_9_Pro_XL**
emulator hosted on Windows. The smoke test checks native Rust calls, real SQLCipher
cache close/reopen, encrypted file headers, and rejection with a missing or wrong
database key. It does not connect to Supabase.

The two native bridge tests require `VEIL_TEST_LIBRARY` to point to the host-built
library; ordinary `flutter test` skips those two tests when that variable is
absent. [Testing instructions](docs/TESTING.md) give the commands and explain
which checks use native code versus mocks.

A hosted service smoke also passed private-room password checks, ownership RLS,
MLS admission, Presence, authenticated messages in both directions, and peer
readmission using two independent anonymous sessions and real Rust crypto. Its
host secure/local stores were in-memory test doubles. The synthetic room was
deleted; two disposable anonymous Auth records may remain. A separate
public-channel recheck on **November 27, 2026** passed with explicit server
`PrivateOnly` rejection after public access was disabled. That recheck created
no Auth or database records and did not rerun the functional hosted suite.

A configured dual-ABI APK was also built and ZIP-checked, then the normal app on
a **visible Pixel_7_Pro Android 17 emulator** exchanged messages with a host peer
in a public synthetic room. Force-stop/relaunch retained the nickname and both
messages, and reopening the room re-established the encrypted session; sending
another message after restart was not tested. This used one Android app and one
host peer; cleanup verified deletion of the synthetic room.

Two-mobile-device Supabase chat, the pgTAP suite, and iOS builds/runtime tests
**have not been executed**. No test result here constitutes an independent
security audit or latency benchmark.
