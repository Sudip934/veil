Vendored from https://github.com/fzyzcjy/cargokit at commit
`6f7144d192b04075acd73af2656cdebb1d3e4055`, the revision pinned by the official
flutter_rust_bridge v2.13.0 integration template.

Only operational build scripts, the Dart build_tool, CMake/Gradle integrations,
upstream README and license are included. Local modification: remove the bare
`env` command from `build_pod.sh`; an app build must not print unrelated
developer environment variables (which can include credentials) to build logs.
