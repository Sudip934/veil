# Accounts and device-local profiles

Veil supports two sign-in methods. Neither uploads the local display name, MLS
private identity, group ratchets, SQLCipher key or message-history database.

- **Email and password:** verified email, a password of at least 12 characters,
  simultaneous sign-in on multiple devices, and email-code password recovery.
  Supabase Auth receives the email and password over TLS. This is an identifiable
  account, not an anonymity feature.
- **24-word phrase:** a fresh 256-bit random English BIP39 mnemonic with checksum.
  The app shows it once, asks the user to save it and checks three randomly chosen
  words before enrollment. There is no phrase reset, reminder or support recovery.
  A missing phrase cannot be reconstructed from a signed-in device. Use only a
  newly generated Veil phrase; never enter cryptocurrency-wallet recovery words.

Account authentication does not hide IP addresses, timing, Auth UIDs, public
device keys or relay membership metadata. Do not describe either option as full
anonymity. A still-signed-in device can continue accessing its local profile;
losing the phrase means losing the ability to sign in again.

## What stays on each device

After first sign-in on a device, the user chooses a local display name. Names are
not added to Auth user metadata. A name is carried in MLS-encrypted messages;
private-room member profiles may additionally carry it under the password-derived
room secret. Public-room metadata keys are public, so public member records omit
the name entirely. Old public profile ciphertexts are removed by the device
membership migration. Members without a locally known name appear by device-key
fingerprint. Display names are self-asserted, not verified real identities.

Every account has its own secure-storage namespace, SQLCipher file/key and device
MLS identity. Logging into the same account on a second device creates a separate
device profile. Old messages, local names, private-room passwords and MLS state
are not downloaded or synchronized. Reinstalling or clearing app data can still
lose the local history and founder key permanently. A phrase recovers account
access, not those device secrets.

Existing device-only profiles are bound once to their current anonymous Auth UID.
Creating an account upgrades that same UID, preserving the existing local profile
and room ownership. A legacy profile must gain its own sign-in before switching
to another account. It cannot be merged into an already existing account. Legacy
data with no remaining Auth session is preserved as orphaned storage and is never
silently assigned to the next user who signs in.

Sign-out affects this device's session. It keeps encrypted local files so the
same account can reopen them later; it does not wipe or upload them. Notifications
are disabled, queues cancelled and preview trust cleared before account changes.
The user must explicitly opt in again. The device PIN remains an application-wide
local lock, independent of account credentials.

## Multiple devices and server ownership

The `account_devices` migration permits a separate membership row for each
`(room, account, device key)`. New devices need normal room admission, the private
room password where applicable, and the original founder online. Leaving/removing
a device affects that device; banning affects the account and its verified keys.
Push recipients must match an active device membership, not just an account UID.

The original founder's device key remains the MLS authority. Signing in elsewhere
does not copy that key or turn the second device into another founder. Existing
founder availability and missed-Commit limitations still apply.

## Supabase setup

For the website SQL Editor, run the complete generated
`supabase/INSTALL_OR_UPDATE.sql` file. It checks the installed schema, applies
missing migrations in one transaction, and can be run again. It stops on an
incompatible or partially edited schema instead of silently accepting it.
Back up production data before applying schema updates.

For CLI migration workflows, apply these files in filename order. If a source
migration was already applied manually, reconcile its migration history first;
do not rerun a non-idempotent source file:

1. `20261126000000_rooms.sql`
2. `20261127000000_server_membership.sql`
3. `20261127010000_push_devices.sql`
4. `20261127020000_account_devices.sql`
5. `20261127030000_seed_accounts.sql`

In Auth configuration, enable Email sign-ups, email confirmation, anonymous
sign-ins and manual identity linking. Anonymous sign-in is used only as a
rate-limited initial enrollment identity for phrase registration and by existing
legacy profiles. New app installations display the account chooser first.
Configure SMTP/email delivery and valid production URL settings. Include
`{{ .Token }}` in the Confirm signup, Change email address and Reset password
email templates for the in-app code flows. Email-only anonymous upgrades verify
the new address before adding a password. The verification screen also offers
completion after a confirmation link has been opened.

Keep public Realtime channel access disabled. The app's publicly discoverable
rooms still use authenticated private Realtime channels.

Deploy the phrase-enrollment function:

```sh
supabase functions deploy seed-account --project-ref YOUR_PROJECT_REF
```

The function receives Supabase's standard server-side environment variables. No
service-role key belongs in Flutter. Its gateway `verify_jwt=false` setting does
not make enrollment unauthenticated: the handler validates the bearer with
`Auth.getUser`, requires an anonymous user, checks the database protocol guard,
and upgrades only that verified UID. It rejects extra request fields, including
phrases or names. A normal account cannot be converted or overwritten.

## Phrase protocol and limits

The mnemonic entropy is processed locally by HKDF-SHA256 with separate login-ID
and authentication-password contexts, bound to the Supabase project origin. The
opaque lowercase base32 login identifier uses a reserved `seed.veil.invalid`
email alias that cannot receive recovery email. The 49-character derived
authentication password is sent to Supabase Auth over TLS; the phrase and entropy
are never sent. This is password-based Auth using a high-entropy derived secret,
not a zero-knowledge authentication protocol. Do not reuse the phrase elsewhere.
Changing the project origin changes the derived credentials and needs a planned
migration rather than silent re-derivation.

The seed migration prevents normal Auth operations from changing the bound
phrase account email, password hash, phone, account method or adding alternate
identities. It intentionally prevents password resets and credential rotation.
The infrastructure administrator could remove database guards or impersonate an
Auth user; the application does not claim protection against the administrator
of its authentication service. A future GoTrue password-hash upgrade also needs
a planned compatibility review because the hash is immutable.

## Verification scope

Credential derivation, checksum validation, Auth HTTP fixtures, account storage
isolation, UI flows, membership RLS/RPCs and enrollment-handler authorization have
local automated tests. These are not evidence of deployment, SMTP delivery,
real two-device account sign-in or a hosted GoTrue upgrade. Live account testing
requires the Auth settings, migrations and function above. Do not capture a real
generated phrase in test screenshots, logs or bug reports.

Primary references: Supabase's anonymous-user linking and Flutter password-auth
documentation, GoTrue's Auth implementation, and the BIP39 specification. See
the source and tests alongside `account_auth_service.dart`, `seed_phrase.dart`
and `supabase/functions/seed-account/` for the implemented protocol.
