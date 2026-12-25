# Security model and operating limits

This MVP uses real MLS application-message encryption. It is an implementation
to review and test, not an audited messenger or a promise of anonymous networking.

## What Supabase receives

The database stores room UUIDs, creator account UIDs, a founder public signing
key, public MLS GroupInfo, room visibility, creation time, a password salt and
verifier for private rooms, and encrypted room metadata. There is no message
table and no server-side MLS private group state. Persistent membership adds
room/auth UID associations, public device keys, membership status, registration
nonces, timestamps, credential bans and private-room encrypted nickname profiles.
Public-room nickname profiles are empty; friendly names come from locally
authenticated MLS message history. The backend can observe the membership graph;
private names remain encrypted. Realtime carries ciphertext
and the public information required to request admission. Never log bridge
requests, plaintext, the SQLCipher key, private identity bytes, passwords or
decrypted MLS state in production.

Supabase still observes IP addresses, authentication tokens, room subscriptions,
public identity keys, presence, traffic size and timing. End-to-end encryption
does not hide those facts. Email accounts also reveal their email address to
Supabase Auth. Phrase accounts use an opaque derived login and an initial
anonymous enrollment identity; neither method makes the network connection
anonymous. Display names stay in the device profile and encrypted conversations,
never plaintext Auth metadata. See `ACCOUNTS.md` for credential and recovery limits.

## Public discovery is intentionally public

A public room publishes its metadata key alongside its encrypted name and
description. Any signed-in client, including the operator acting as a normal
client, can recover that metadata and request admission to a public room. That
key is not an MLS application-message key. Public names and automatic public
admission cannot provide secrecy from an operator who also joins as a member.

Only the private-room metadata key remains password protected. A blanket claim
that the developer can never read *any* database content would be inaccurate:
discovery fields and public-room metadata are necessarily public. The intended
confidentiality boundary covers private metadata and MLS messages for epochs to
which the observer has not been admitted.

## Private-room passwords

Rust derives independent authentication and metadata/welcome keys using
Argon2id and domain separation. Only the authentication key goes to
`verify_room_access`; it cannot decrypt metadata or a Welcome. The server stores
its SHA-256 verifier. The client must independently validate and decrypt the
metadata even if that RPC returns true: a modified backend can lie about a
boolean but does not thereby obtain the separate encryption key.

The public salt and verifier permit offline password guessing after a database
read. Argon2id slows guessing; it does not turn a weak password into a strong
secret. Use high-entropy passphrases. This construction is not a PAKE. A password
holder is authorized for the room's password-protected admission protocol.

Private-room handshake data, Welcome and Commit transport envelopes are also
protected with the room secret. An attacker who learns only the authentication
key or its verifier must not be admitted. Passwords are not sent to Supabase.
Room secrets and local identity/MLS state must not be exported to the discovery
table, including inside `mls_group_info`.

## Realtime authorization versus MLS membership

Both public and private application rooms use a Supabase `private: true`
channel named `room:<room_uuid>`. After the membership migration, Realtime
policies require a signed-in UID, an exact topic match, the Broadcast/Presence
extension and a pending or active, non-banned membership registration. Private
registration requires the separate password-derived authentication proof; an
already verified active registration can reconnect without resending it. The
proof is retained in OS secure storage, not preferences. Older installations
must enter the private-room password once more to create their registration.

Registration authorizes only encrypted relay access. It does not grant MLS
keys. The founder verifies the requesting device's signature over its auth UID,
registration nonce, room, target key and fresh KeyPackage, checks those values
against the current database row, then approves the row and generates an MLS
Commit/Welcome. A copied public key in an unverified pending row cannot prove
possession. Direct writes to membership and ban tables are denied to application
clients; owner-only RPCs approve or moderate them. A founder remains trusted to
choose whom to admit. No plaintext private nickname is written to those tables.

The application puts only a public device key in Presence. The displayed online
count measures transport presence, including clients not admitted to MLS; it is
not a verified room-member count. Presence is an untrusted online hint, not proof
that a key belongs to an MLS member. Authenticate received
application senders using the MLS credential, never a nickname, outer JSON sender
field, Supabase UID, or unauthenticated presence payload. Nicknames are display
labels inside encrypted application content.

The room creator is the sole admission and rotation coordinator in the MVP. It
must match the founder credential pinned in encrypted metadata, discovery and
local secure storage. Join requests are signed by the requesting identity and
Rust binds that identity to its KeyPackage credential. Admission, Commit and
epoch announcements are signed by the founder in addition to their outer room
encryption. Membership changes run on one serialized queue. A joining client
needs the creator online; public GroupInfo alone cannot decrypt or join a group.
The discovery `mls_group_info` remains the initial epoch-zero public snapshot;
it is not continuously updated and is not used as a live membership checkpoint.
Admission uses a fresh KeyPackage and a founder-signed MLS Welcome instead.

The creator persists consumed KeyPackages, request identifiers and its latest
admission response atomically with the new group state in its encrypted local
database before broadcasting. A repeated request cannot cause another Commit;
only an exact retry of the latest response at its current epoch can retransmit
that Welcome. The replay journal is deliberately not evicted. A room supports
at most 256 successful admissions/re-admissions over its lifetime and 100
simultaneous MLS members. Further admissions require a new room; existing room
messages can continue. This limit also bounds the journal's storage use. Public
admission remains susceptible to participant spam or intentional exhaustion.

A malicious backend can replace discovery information on a first visit;
there is no external identity directory or safety-number verification in this
MVP. Existing clients must preserve their local trust anchor and reject a
mismatched group or founder. Protecting first contact against an active operator
requires out-of-band fingerprint verification or a separately trusted directory.

## Server administration, bans and leaving

Only the immutable creator auth UID and pinned creator signing identity expose
owner controls in the app. SQL independently enforces the creator UID for
metadata edits, approvals, removal, banning, unbanning and server deletion.
Owners can edit the encrypted name and description. Visibility, password salt,
verifier and metadata-key changes are rejected: safely changing those requires
an explicit rekey protocol rather than a cosmetic setting toggle. Owners cannot
leave an orphaned server; they must explicitly delete it. Deletion cascades its
membership and ban records, and does not erase other devices' prior local history.

Removing or banning a verified member updates persistent authorization and
creates a real MLS Remove Commit, advancing the epoch. The founder persists
that new state before broadcasting or sending more messages. Its serialized
queue reconciles active, verified database credentials with the MLS tree before
processing admissions or sending/receiving application messages, and polls
membership every four seconds while connected. A removed credential cannot
decrypt messages from the new epoch even if it retains its old group snapshot.
This is tested with three real Rust MLS participants, including successful
continued decryption by the remaining member. A pending, unverified request is
banned by auth UID only, so an attacker cannot poison the credential ban list
by copying someone else's public key into a pending row.

A member can mark their own membership left and disconnect. They cannot clear
a ban through a leave call. Leaving while the founder is offline does **not**
magically rotate the MLS epoch: other already connected devices may still use
the old epoch until the founder reconnects and processes the removal. A device
that dishonestly retained old secrets may decrypt old-epoch traffic in that
interval. The founder reconciles departures before resuming its own sending.
Realtime may cache authorization for an existing socket; MLS epoch removal is
the confidentiality control, not a promise of immediate socket eviction.
Missed removal Commits require the same fresh admission as other missed epochs.

Bans persist for the anonymous auth account and its verified public device
credential. Unbanning does not silently restore active membership; it permits
a new signed admission. An individual who creates a completely new anonymous
account and signing identity may request public admission, or private admission
if they still know its password. The app has no verified human identity with
which to prevent that evasion. Ban/remove operations do not revoke access to
plaintext or local encrypted history the member previously received. Discovery
can still show a server after leaving so an eligible user can explicitly rejoin.

## State, forward secrecy and recovery

MLS encrypt/decrypt/Commit processing mutates local ratchet state. Persist the
new state before exposing a successful operation or sending its ciphertext;
serialize per-room operations so two tasks never use the same prior state. A
failed durable state write disables that session and stops further operations
and transmissions until the room is reopened. Even an authenticated MLS message
containing rejected application JSON consumes and persists its receiving ratchet
state. Reject invalid/replayed MLS data. Keep local state and cached chat history inside
the SQLCipher database, with its random encryption key in OS secure storage.
Store identity private keys in OS secure storage as well. Availability and
hardware backing depend on device and platform configuration; a compromised,
unlocked device can read data that its legitimate user can read.

MLS provides epoch secrets and ratchets, but post-compromise recovery requires
an uncompromised member's accepted update and deletion of old secrets. It is not
an unconditional guarantee after permanent endpoint compromise. Encrypted local
history intentionally remains readable to that device and is outside transcript
forward secrecy if the local database key and ciphertext are both compromised.

Broadcast is an online delivery path without a database inbox in this project.
`ack: false` minimizes acknowledgement overhead but cannot confirm that another
device received a message. The UI must not equate a completed send with delivery.
Disconnected members may miss ciphertext and epoch Commits. A channel reconnect
disables the session until the user reopens the room; non-creators perform fresh
admission even when local history exists. A signed higher epoch in a Commit or
the creator's 15-second epoch announcement also disables a client that missed
the required transition. These announcements do not establish freshness if a
malicious relay withholds them. The client cannot guarantee detection of a
withheld Commit before sending another old-epoch message, and it cannot prevent
the relay from dropping or delaying traffic. It never treats untrusted
application-envelope epochs as evidence of a key change. The creator adds fresh
MLS update entropy every five minutes while connected. There is no offline
message sync or server history replay, and no guaranteed sub-50 ms latency.

Email/password and 24-word phrase sign-in recover account access across devices,
not device-local MLS identities, history or founder keys. Email accounts allow
verified-email password recovery; phrase accounts have no reset. Legacy
anonymous profiles must gain an account before switching away. Clearing app
storage or uninstalling can lose local history and creator access permanently.
Device backups must exclude unencrypted secrets. See `ACCOUNTS.md` for storage
isolation, enrollment, irrecoverability and authentication-operator boundaries.

## Local application lock and optimistic state

The optional six-digit application PIN is never stored directly. Its verifier
uses a fresh 32-byte random salt and PBKDF2-HMAC-SHA256 with 600,000 iterations,
derived in a separate isolate. The versioned verifier and attempt ledger live in
OS secure storage. Attempts are charged durably before comparison. Starting with
the fifth failed attempt, a 30-second delay grows up to 15 minutes and survives
controller/app restart. Read, parse, or write failures keep the gate closed.

PIN changes and disabling require the existing PIN. Optional biometrics require
enrollment and the OS biometric-only authentication prompt. Cancellation or
backgrounding during authentication does not unlock the gate. The app does not
mount protected routes before initial verification, and later locks cover those
routes without exposing them to input or accessibility. There is no PIN recovery.
The custom on-screen keypad displays only six masked dots; no editable PIN field
or operating-system keyboard is mounted. Accessibility announces entered length,
not the PIN. Changing the entry UI does not change the verifier or attempt ledger.

This gate restricts application UI access; it does not re-encrypt the SQLCipher
cache key with the PIN, prove hardware-backed storage, or block a compromised
endpoint. Flutter lifecycle covers are not a guarantee that the operating system
cannot capture a screenshot or app-switcher snapshot. There is no remote wipe.

Pending message bubbles are provisional UI state. The composer updates immediately
while the serialized MLS operation still persists its ratchet before transmission.
Neither a pending bubble, a completed relay attempt, nor a push alert is a delivery
receipt. A failed attempt can have reached some peers; editing and resending is an
explicit new message rather than a claim that an earlier transmission was undone.

## Optional notifications

Private live alerts and push payloads contain message counts only, never names,
server names, message plaintext, or keys. The backend reads room privacy from the
database and constructs the payload; it does not trust a caller-supplied privacy
flag. Public previews use per-device encrypted envelopes and are decrypted only on
the recipient device. Neither the Edge Function nor FCM/APNs receives their
plaintext. Users can disable previews or notifications. See
`docs/NOTIFICATIONS.md` for the routing schema, JWT/member authorization, rate
limits, provider configuration, preference synchronization and delivery limitations.

Public preview encryption uses a dedicated long-lived recipient key rather than
the MLS ratchet. Compromising that notification key can reveal recorded public
preview envelopes; it does not reveal MLS message keys. Count-only alerts avoid
this separate preview exposure. Notification trust also depends on the last
authenticated MLS membership snapshot cached on the recipient device.

Push is not an encrypted offline inbox. Receiving an alert does not make missed
Broadcast ciphertext available later. Provider configuration is optional and
inactive in builds without the Firebase application identifiers. Provider signing
credentials and Supabase service-role access remain server-side only.

## Backend deployment and checks

1. Apply `supabase/migrations/20261126000000_rooms.sql`, then
   `supabase/migrations/20261127000000_server_membership.sql` to a dedicated project.
   Optional push routing also uses `20261127010000_push_devices.sql` and the
   `send-message-push` Edge Function described in the notification setup guide.
   The migration alters only application objects and installs supported policies
   on `realtime.messages`. Current hosted projects already enable RLS there and
   forbid altering Realtime-owned tables.
2. In the hosted project's Auth settings, enable anonymous sign-ins. Local
   `supabase/config.toml` enables `auth.enable_anonymous_sign_ins` and Realtime.
   Keep sign-in rate limits enabled. No service-role or secret API key belongs
   in Flutter; use only the project's publishable/anon key.
3. In hosted Realtime settings, disable **Allow public access** so a modified
   client cannot bypass authorization using a public channel. This is a service
   setting, not something an application SQL migration enables. Confirm that
   private channel joins succeed with the signed-in JWT and fail without one.
4. Run `supabase start`, `supabase db reset`, then `supabase test db` locally.
   `supabase/tests/database/rooms_test.sql` checks both anonymous signed-in users,
   unauthenticated denial, ownership, immutable identity, constraints, verifier
   behavior, both Realtime extensions, topic isolation and unsupported
   persistence denial. The test inserts synthetic authorization probes inside a
   transaction that is rolled back; the application never inserts Realtime rows.
   `membership_test.sql` adds owner-only admission/moderation, private password
   proof registration, membership RLS, leaving, persistent bans, re-admission
   after unban and protection against copied-key ban poisoning. A supplementary
   PostgreSQL WASM runner is available as `tool/validate_membership_sql.mjs` when
   Docker is unavailable. It supplies test auth/Realtime schemas, a SHA-256 digest
   wrapper and assertion functions equivalent to this suite's pgTAP calls; it
   does not test the hosted Realtime service or replace local Supabase pgTAP.
5. Smoke-test at least two real clients: admission, private-room wrong-password
   rejection, encrypted send/receive, reconnect and missed-Commit handling,
   duplicate/out-of-order traffic, and restart persistence. Database tests alone
   cannot validate WebSocket settings, mobile keystores, native library packaging
   or MLS behavior.

Applying the SQL and validating hosted settings are administrative deployment
steps. The app's public connection details do not grant permission to apply
migrations or change those hosted settings.

## Primary references

- [Supabase Realtime authorization](https://supabase.com/docs/guides/realtime/authorization)
- [Supabase Realtime settings](https://supabase.com/docs/guides/realtime/settings)
- [Supabase Broadcast](https://supabase.com/docs/guides/realtime/broadcast)
- [Supabase anonymous sign-ins](https://supabase.com/docs/guides/auth/auth-anonymous)
- [Supabase local configuration](https://supabase.com/docs/guides/local-development/cli/config)
- [MLS protocol, RFC 9420](https://www.rfc-editor.org/rfc/rfc9420)
