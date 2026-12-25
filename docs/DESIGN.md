# Veil interface

Veil uses one custom visual language on Android and iOS. Flutter's platform
behavior stays native; the application does not switch between Material and
Cupertino visual components.

## Visual system

- Appearance always follows the device, including changes while Veil is open.
  Dark canvas and surfaces are exactly `#000000`; Light uses `#FFFFFF`.
  Primary controls and outgoing messages invert
  those colors. Neutral gray is reserved for secondary type and fine borders.
- There are no gradients, tinted cards, surface elevation, or decorative shadows.
- Bundled Manrope provides the same typography on both platforms without a
  network font request. Its license is in `assets/fonts/OFL.txt`.
- Phosphor supplies interface icons through `VeilIcon`: one 22×22 logical-pixel
  canvas and Regular weight for every interface glyph, with no per-screen size
  overrides. Icon buttons retain a 48×48 minimum target. The Veil mark is a custom vector
  drawn in Flutter and reproduced in the native launcher/splash assets.
- Ordinary icon buttons are borderless. Their invisible 48×48 touch target is
  separate from the 22×22 glyph; keyboard focus still gets an explicit indicator.
  Primary buttons are 48 pixels high. Browser headings use 32 pixels, chat empty
  states use 24, and standard content uses 12–14 pixels. Keep 20-pixel page margins,
  compact rows, and usable larger-text scrolling instead of oversized hero art.
- Shared controls, notices, dialogs, typography, and color roles live in
  `lib/widgets/common_widgets.dart` and `lib/design/veil_theme.dart`.

## Appearance

The app uses `ThemeMode.system` and responds to platform brightness changes in
real time. There is no Appearance row, theme selector, or saved color-mode
override; choices saved by earlier builds are ignored. System bars and every
active route use the matching theme. The server browser's Settings button opens
an extensible list containing App Lock and Notifications.

## Responsive interaction

Sending clears the composer and inserts a pending bubble immediately, while the
serialized crypto/storage/relay operation continues. Multiple messages can queue
without freezing input. Pending is not delivered: successful relay attempts remain
unconfirmed, and failures stay visible with an explicit edit-and-resend action.
The UI never releases ciphertext before its changed MLS ratchet is durable.

Refreshing preserves the current server list. Cached chat history appears before
network membership checks complete. Security actions show immediate progress and only report success
after their authorization, storage, or key-rotation operation finishes.

## Privacy and administration

App Lock supports a six-digit PIN and optionally enrolled platform biometrics.
PIN entry uses six masked dots and an on-screen numeric keypad, with backspace
and an explicit action when all six digits have been entered. Setup progresses
through choosing and confirming the PIN, with a current-PIN step when changing
it. PIN routes and confirmation dialogs never open the operating-system keyboard.
Its separate lock route covers every application route on lifecycle changes and
does not mount protected content before startup verification. This is a UI access
gate over the existing encrypted cache, not a second encryption layer or a
guarantee that operating-system screenshots and task-switcher snapshots are blocked.

Private notification content is a count only. Public previews can include the
server, sender, and message when enabled. Server settings provide owner editing,
membership moderation, and deletion; regular members can leave. Confirm destructive
actions, label unverified join requests, and surface failed key synchronization.
Keep discovery separate from membership: a public room can remain discoverable
after a user leaves it.

## Native behavior and accessibility

Keep the standard route transition infrastructure, Android back handling, iOS
edge-swipe navigation, platform scrolling, text selection, keyboard actions, and
safe areas. Do not force the theme's platform. Keep native text editing for chat,
names and passwords; the PIN uses the requested custom keypad. System bars adapt
to device appearance.

Custom controls expose labels, selected/disabled state, focus indicators, and
keyboard activation, with at least 48 logical pixels for touch targets. Layouts
scroll for smaller screens, larger text, and keyboards instead of disabling text
scaling. Entry and press animations are restrained; reduced-motion preferences
remove spatial animation and spinner rotation.

Native launch screens and the running application follow device appearance.
Widget tests can check shared layouts configured for both platforms; actual
iOS navigation, rendering, and Keychain behavior still require macOS/Xcode.
