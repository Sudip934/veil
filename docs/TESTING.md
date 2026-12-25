# Verification and test commands

Run these commands from the project root with the Flutter and Rust dependencies
installed. Keep `Cargo.lock` and `pubspec.lock`. Native builds require the
appropriate compiler, SDK and platform toolchain in addition to the package
dependencies.

## Checks completed during implementation

| Check | Observed result and scope |
| --- | --- |
| Rust unit tests | Passed against the actual OpenMLS/AEAD implementation. |
| Flutter static analysis | Passed. |
| Flutter unit/widget tests | Passed; UI, discovery transport and secure-storage helpers use test doubles where appropriate. |
| Native Dart bridge tests | Passed on Windows with the real generated FRB bindings and a host-built Rust DLL. |
| Android debug APK | Configured dual-ABI APK built; ZIP inspection confirmed ARM64/x86_64 Flutter engines and x86_64 Rust/SQLCipher libraries. |
| Android native smoke test | Passed on the local Pixel_9_Pro_XL Android emulator hosted on Windows, using real Rust, platform secure storage and SQLCipher. |
| Hosted Supabase service smoke | Functional checks passed with two anonymous sessions, real Rust MLS, hosted Auth/RLS/Broadcast/Presence, and isolated in-memory host stores; see scope below. |
| Hosted channel security probes | Unauthenticated private joins and nonexistent private topics were denied. The separate November 27 public-channel recheck passed with explicit `PrivateOnly` rejection after public access was disabled; it did not rerun the functional suite. |
| Visible Android app with hosted peer | Passed on the visible Pixel_7_Pro Android 17 emulator: normal onboarding, public-room admission, bidirectional messages, force-stop/relaunch and persisted history with an encrypted session re-established. One Android app plus a host peer; no post-restart send tested. |
| Supabase pgTAP / two-mobile-device chat | Not executed: no local Supabase database was running; neither the host-only smoke nor the Android-plus-host run used two mobile devices. |
| iOS native build and runtime | Not executed; requires a macOS/Xcode validation host. |

No fixed aggregate test count is recorded here because suites are still being
extended. Passing these checks does not constitute a security audit, validate
every deployed workflow, or establish a latency bound.

## Compact UI, app lock and membership update: November 27, 2026

The following checks apply to the updated source, including optimistic message
composition, compact Phosphor controls, nested settings, local app lock, server
moderation and encrypted notification previews:

| Check | Observed result |
| --- | --- |
| Full Flutter analysis | No issues. |
| Full Flutter tests | 95 passed, including the real Windows Rust bridge, optimistic pending/failure states, cached history before connection setup, live system appearance, six-dot PIN/keypad flows, PIN attempt persistence, member permissions and notification cryptography/privacy. |
| PostgreSQL WASM fixture | All three migrations applied; 101 assertions passed (41 base, 26 membership, 34 push). Uses mocked auth/Realtime schemas and assertion helpers; not hosted Supabase or a local Supabase pgTAP run. |
| Edge Function | Deno type check and all four opaque-payload/privacy tests passed. |
| Independent cryptographic fixture | Node/OpenSSL verified the Dart fixture's X25519, HKDF-SHA256, AES-256-GCM and Ed25519 signature, including tamper rejection. |
| iOS native project structure | Static target, file, plist, entitlement and extension-embedding checks passed. Six native XCTest cases are present but have not run. |
| Updated Android APK | Dual ARM64/x86_64 debug build completed at 14:51 IST; installed over the existing app without clearing its data. See the current visible check below. |

Appearance is now automatic, with no Appearance destination or manual theme
choice. Widget tests change platform brightness while Settings remains open,
verify the live app and system bars, and confirm that legacy saved theme choices
cannot override the device. PIN entry uses six dots and an on-screen keypad in
setup, unlock and confirmation dialogs; no editable field or OS keyboard is
mounted. The PIN tests include 320-by-640 layouts at 1.6-times text scale.

### Visible check of the current APK

Mobile MCP drove the visible Pixel_7_Pro Android 17 emulator using the current
APK. Settings showed App lock and Notifications with no Appearance destination.
The custom keypad passed PIN setup and confirmation, rejection and clearing of
an incorrect PIN, correct unlock, and locking after Home/reopening the app. No
Android keyboard appeared in those PIN flows. The temporary test PIN was then
removed and App lock was verified off.

The Android Display settings switch was changed Light → Dark → Light. Resuming
the existing Veil process showed the corresponding white → black → white
interface. Final full-resolution captures had background pixels `#FFFFFF` and
`#000000`, respectively. An earlier gray framebuffer capture did not recur in
these final captures; its cause was not established, and no speculative app color
override was added. Evidence is saved in ignored `.tools/qa-final-system-light.png`
and `.tools/qa-final-system-dark.png`.

The emulator remains visible on the server browser in its original Light mode,
with the nickname and existing `test` room preserved. This pass did not create or
moderate rooms, rerun hosted messaging, test notifications, or exercise native
biometrics.

The hosted smoke tests below predate the new membership and push migrations.
Those migrations, the new Edge Function and Firebase/APNs configuration have
not been deployed or tested against the hosted project in this update. Native
iOS compilation, signing, biometric runtime and actual FCM/APNs delivery remain
unverified. Missing Firebase identifiers intentionally leave remote push inactive.

## Hosted service validation on November 27, 2026

The configured project's functional service smoke used two independent anonymous
Auth sessions and the actual AppService, RealtimeChatService and generated native
Rust bridge. It verified private-room creation, locked discovery, wrong-password
rejection, correct metadata unlock, owner-only UPDATE/DELETE, founder admission,
two-client Presence, authenticated MLS messages in both directions, and peer
disconnect/readmission followed by another message. The synthetic room was
deleted and its absence was verified. Two disposable anonymous Auth records may
remain because the test used no administrative credentials.

Secure storage and the local cache in this host smoke were isolated in-memory
test doubles. The separate Android smoke checks real platform storage and
SQLCipher; neither test establishes a complete two-mobile-device app flow.

The initial public-channel probe found public Realtime access enabled. After
**Allow public access to channels** was disabled, a separate recheck on
**November 27, 2026** passed with explicit server `PrivateOnly` rejection. This
recheck created no Auth or database records and did not rerun the functional
hosted suite. The earlier probes also denied a nonexistent private room topic,
unauthenticated private-channel joins, and unauthenticated REST access to the
room table and password RPC.

## Visible Android application validation on November 27, 2026

The normal configured debug APK was built for `android-arm64,android-x64`.
ZIP inspection confirmed both Flutter engine ABIs and the x86_64 Rust and
SQLCipher libraries. A **visible Pixel_7_Pro Android 17 emulator** opened the
normal app, completed nickname onboarding as `Visible Test`, and loaded the
server browser. Mobile MCP element references drove the app; desktop automation
only brought the emulator window to the foreground.

The Android app joined a host founder's synthetic **public** room through the
configured Supabase backend and showed two relay connections. The messages were
`Hello from the visible emulator` (sent) and `Received on the test peer.` (received).
The app was then force-stopped and relaunched through Mobile MCP. The nickname
persisted, and reopening the room showed both messages and re-established the
encrypted session using real Android secure storage and SQLCipher. No further
message was sent after restart, so this result does not establish post-restart
sending.

After the app returned to the browser, host cleanup verified deletion of the
synthetic room; `.tools/visible-peer.log` recorded deletion verification and
`All tests passed!`. One disposable host anonymous Auth record may remain from
this run, in addition to the two records from the earlier host-only smoke. The
emulator retains its normal anonymous account. This was one visible Android app
and one host peer, not two phones; pgTAP and iOS validation remain unexecuted.

## Unified interface validation on November 27, 2026

This earlier run covered the former manual Appearance selector. The current
revision removes that selector, follows device appearance automatically, and
uses a six-dot custom PIN keypad; see the latest update checks above.

The interface revision uses shared monochrome controls, bundled Manrope and
Phosphor Regular icons on both platform configurations. All interface icons use
the same 22-by-22 logical-pixel canvas; icon buttons retain 48-by-48 frames.
Hugeicons was removed from source and dependencies after the icon-pack change.

The full Flutter suite passed **48 tests**, including both real Windows Rust
bridge cases with `VEIL_TEST_LIBRARY` set. The added checks cover saved
Dark/Light/System appearance, reconstruction through the real application,
operating-system brightness changes, fixed icon geometry/weight, reduced motion,
keyboard activation, and layouts at 320-by-640 with 1.6-times text and a keyboard.
Static analysis of `lib` and `test` reported no issues. Android resource
compilation and native icon/image/XML checks also passed.

The configured ARM64/x86_64 Android debug APK was rebuilt and installed on the
**visible Pixel_7_Pro emulator**. Mobile MCP drove a visual check of the browser
in light and dark modes, Appearance selection, and the create-server dialog.
The saved light choice survived the APK update; after choosing Dark, an actual
force-stop/relaunch retained the nickname and appearance. The app was left open
on the dark browser. These visual checks did not create a server or send chat
messages and do not rerun the earlier hosted messaging suite. iOS widget
configuration checks do not establish an iOS build or native-runtime result.

## Rust and ordinary Flutter tests

```sh
flutter pub get
cargo test --manifest-path rust/Cargo.toml --locked
flutter analyze
flutter test
```

`flutter test` runs the tests under `test/`. Without `VEIL_TEST_LIBRARY`, the two
tests in `test/crypto_bridge_test.dart` explicitly **skip**; other tests passing
does not imply that the native bridge was loaded. The Android integration test
under `integration_test/` is a separate device run.

## Real generated bridge on Windows

Build the Rust library for the Windows host using a configured MSVC or GNU Rust
toolchain. Then use PowerShell:

```powershell
cargo build --manifest-path rust/Cargo.toml --locked
$env:VEIL_TEST_LIBRARY = (Resolve-Path 'rust/target/debug/rust_lib_veil.dll').Path
flutter test test/crypto_bridge_test.dart
```

Keep the variable set when running the full `flutter test` suite to include the
native bridge cases. If `CARGO_TARGET_DIR` is customized, point it at the actual
DLL output instead. A nonexistent DLL produces a test failure, not a successful
skip.

These tests use native operations through the generated bridge to create two
identities, admit a peer with a single-use KeyPackage, reconstruct persisted
snapshots, exchange Unicode JSON messages, authenticate senders, reject modified
ciphertext and replay, process rotation, and exercise password-key separation and
AEAD context binding. Snapshot reconstruction is a serialization test, not a
full mobile process-restart test. These tests do not open a Supabase channel or
the mobile database.

The Linux CI workflow builds the host Rust library before testing and sets
`VEIL_TEST_LIBRARY` to `rust/target/debug/librust_lib_veil.so`, so the native
bridge cases are enabled there as well. This describes the checked-in CI
configuration; it does not claim that a remote CI run has completed.

## Android native smoke test

Start a dedicated development emulator in a **visible window** and find its
current ID. All emulator test runs for this project must remain visible.

```sh
flutter devices
flutter test integration_test/native_smoke_test.dart -d <device-id>
```

Replace `<device-id>` with the ID reported by `flutter devices`. The completed
implementation run used the local Pixel_9_Pro_XL emulator on Windows. No
Supabase URL or key is needed because this test calls the native crypto and
local-storage services directly.

The smoke test creates synthetic identity/group/message data, writes the actual
`veil.db` cache in the app's support directory, closes it and reopens it with the
key recovered through platform secure storage. It confirms that the file lacks
a plaintext SQLite header, rejects an opening query without a database key,
rejects an incorrect key, and recovers the stored state/message with the correct
key. The missing/wrong-key checks use the linked SQLCipher library. They do not
claim that a separate ordinary-SQLite binary was loaded.

Use a development emulator because the test writes synthetic data to the app's
cache. Database reopen occurs within the test process; this check does not prove
uninstall recovery, device-backup behavior, hardware-backed key availability on
every phone, or a complete application restart and authentication flow.

## Android application build

```sh
flutter build apk --debug --target-platform android-arm64,android-x64
```

This command packages an APK for both ARM64 phones and x86_64 emulators without
deploying a backend. The Flutter engine and every native plugin must include the device's
ABI. An APK built with only `--target-platform android-arm64` lacks the x86_64
Flutter engine and crashes on an x86_64 emulator even if the Rust and SQLCipher
plugins also contain x86_64 libraries. The CI Android build uses both targets;
that configuration is not a claim that a remote CI run completed.

To run the actual app, supply a real hosted project's public configuration:

```sh
flutter run --dart-define-from-file=config/dev.json
```

A debug build uses development signing and must not be distributed as a
production release.

## Supabase and iOS validation still required

With Docker and the Supabase CLI available, run the migration and pgTAP tests in
the local development stack:

```sh
supabase start
supabase db reset
supabase test db
```

For further hosted testing, keep anonymous Auth enabled and Realtime public
channel access disabled, and provide the publishable/anon key as described in
the README. Use two clean devices to test public/private discovery, wrong passwords, founder-only
admission, messages in both directions, a third-member Commit, rotation, missed
Commits, reconnect/re-admission and local history after an actual app restart.
Confirm that discovery rows contain no message plaintext or private MLS state.

On macOS, build and run the iOS target with Xcode/CocoaPods and the appropriate
signing setup; run the native smoke test on an iOS simulator/device as well.
Neither Android success nor Windows bridge tests validate iOS linking or its
Keychain configuration. See `SECURITY.md` for the security boundaries and the
known availability and first-contact limitations.

