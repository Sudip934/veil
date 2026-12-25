# Native Rust build integration

This Flutter FFI plugin compiles `../rust/Cargo.toml` as part of Android and iOS
Flutter builds. The Cargo package and library must both be named `rust_lib_veil`,
with `cdylib` and `staticlib` crate types. Android packages
`librust_lib_veil.so`; iOS force-loads the static archive so the generated bridge
symbols survive dead-code stripping. The plugin has no parallel Dart crypto
implementation.

The scaffold is adapted from flutter_rust_bridge **v2.13.0**. CargoKit is vendored
from the exact upstream submodule revision
**6f7144d192b04075acd73af2656cdebb1d3e4055** in the maintained
`fzyzcjy/cargokit` fork. There is no submodule initialization step. Retain both
license files. `cargokit/UPSTREAM.md` records the local build-log privacy patch.

Android requires SDK 36, JDK 17 or later, Android NDK, Rust/rustup and a Flutter
SDK supported by the root app. The minimum Android API is 23; the application
must use at least that API. CargoKit installs missing Rust target standard
libraries and uses the NDK version selected by Flutter. The vendored revision
sets 16 KiB ELF page alignment for arm64 and x86_64.

iOS requires macOS, Xcode, CocoaPods and Rust/rustup; the minimum deployment
target is iOS 13. Run `flutter pub get` in the app, generate the bridge with the
pinned codegen version, and use ordinary `flutter run`/`flutter build apk` or
`flutter build ios` commands. The iOS script resolves `../../rust` relative to
this plugin's `ios` directory. The Android Gradle script uses the same relative
crate location.

These scripts package the native library; successful `flutter analyze` alone
does not validate Android NDK or iOS linking. Build and exercise both platforms
before distributing the app.

Sources:
- https://github.com/fzyzcjy/flutter_rust_bridge/tree/v2.13.0/frb_codegen/assets/integration_template/cargokit/app/rust_builder
- https://github.com/fzyzcjy/cargokit/tree/6f7144d192b04075acd73af2656cdebb1d3e4055
