# iOS encrypted notification previews

The `NotificationService` target is embedded in Runner. It uses Apple CryptoKit
and UserNotifications directly; it does not load Flutter, Supabase, or the MLS
store. The extension never needs a chat encryption key.

All APNs alerts must start with the generic title `Veil` and a generic message
count, even for public servers. The backend includes `mutable-content: 1` and an
encrypted preview for eligible public messages. If the extension does not run,
times out, or cannot authenticate/decrypt the preview, the original alert stays
generic. Private alerts do not carry a preview.

## Signed preview protocol

The FCM/APNs custom data includes `kind=veil_message`, `message_id`, `device_id`,
`private`, `count`, and, only when eligible, `preview`. All values are strings.
`preview` is JSON containing `p` and `sig`. `p` is base64 of the exact UTF-8 JSON
bytes of the following object; `sig` is an Ed25519 signature over those decoded
bytes:

```text
{v:1,room,message,device,sender,e,s,n,c}
```

`sender` is the sender's actual MLS Ed25519 credential. `e` is a fresh ephemeral
X25519 public key (32 bytes), `s` is a random 16-byte salt, `n` is a random
12-byte nonce, and `c` is AES-256-GCM ciphertext followed by the 16-byte tag.
These four values are standard base64. The X25519 shared secret feeds
HKDF-SHA256 with the salt, UTF-8 info `veil-push-preview-v1`, and 32 output bytes.
AES-GCM authenticates UTF-8 `veil-push-preview-v1:<message>:<device>` as AAD.
The encrypted JSON contains `server`, `nickname`, and `text`. Text previews are
limited to 180 UTF-16 code units, matching the sender and Android decoder.

Before decryption, the extension requires that the signed message/device IDs
match the outer payload and this device, and that the sender appears in the
cached actual MLS member keys for that public room. Database profiles and
Presence do not populate this trust cache. Unknown members or rooms produce a
generic alert until the application refreshes its verified MLS membership.
This cache reflects the last verified local MLS state; the extension cannot
learn a membership change missed while the app is offline.

## Keychain and local privacy

Runner and the extension share only the access group
`$(AppIdentifierPrefix)dev.veil.veil.notifications`. Runner's original default
keychain access group remains first, preserving the existing identity store.
The shared group stores the per-device notification private key, its device ID,
verified public-room member keys, and two independent privacy flags. Items are
device-only and available after the first device unlock.

The method channel `dev.veil/notification_keys` supports:

- `saveKey({privateKey, deviceId})`: atomically binds the base64 raw X25519 key to
  its device UUID.
- `saveTrustedKeys({roomId, keys})`: replaces the verified member cache for a
  public room; an empty list revokes all cached senders.
- `setPrivacy({locked})`: blocks previews when notifications/public previews
  are disabled or the app's notification policy requires privacy.
- `setAppLock({enabled})`: an independent local PIN-lock flag.
- `clearKey()`: removes the recipient key so previews fall back to generic.

No channel method returns private keys. PIN storage writes the local app-lock
flag before persisting an enabled PIN record and clears it only after deleting
that record. This does not depend on a successful cloud update. Missing,
unreadable, or malformed privacy flags always redact. Both flags must explicitly
allow previews. The extension checks them again immediately before delivery.

## Signing and verification

On a Mac, select the same Apple development team for Runner and
NotificationService. Their bundle IDs are `dev.veil.veil` and
`dev.veil.veil.NotificationService`. Provision both targets for the shared
keychain group; Runner also needs its existing Push Notifications capability.
If changing the app bundle ID, update the extension ID, the shared access-group
suffix in both entitlements and both Info.plist files, and the matching profiles.
Never place an APNs signing key, FCM service account, or Supabase service-role key
in either target.

`python tool/verify_ios_notification_project.py` checks project syntax/references,
embedding, dependencies, source membership, configurations, and matching unique
plist/entitlement values. `node tool/validate_push_preview_fixture.mjs` checks the
shared synthetic cryptographic fixture independently of Dart. Six XCTest
decoder cases in `RunnerTests/NotificationPreviewTests.swift` cover the fixture,
unknown senders, private/identifier changes, signature tampering, a correctly
signed but corrupted ciphertext, and the 180-unit ASCII/Unicode text boundary.

Windows verification cannot compile Swift, validate Apple signing, or confirm
NSE execution. Build and run the Runner scheme's tests in Xcode on macOS, then
test a signed push-enabled iPhone with public/private alerts, PIN enabled,
previews disabled, device locked after first unlock, missing keys, revoked
membership, and extension timeout fallback. The source and static checks do not
constitute an executed iOS runtime test.
