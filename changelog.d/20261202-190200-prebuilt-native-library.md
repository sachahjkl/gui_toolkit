type: Added

**Prebuilt `gt_native` release archives and Nix native package**: `flake.nix` now exports `packages.x86_64-linux.native` (pushed to `cache.froment.software`), releases publish verified `gt-native-windows-x64.zip` and `gt-native-linux-x64.tar.gz` (glibc 2.36) archives with `.sha256` and source `STAMP`, and `tk build_native` / `toolbox.build_native` resolve `GT_NATIVE_PREBUILT`, local `STAMP`, or the matching release archive before falling back to local Cargo builds (using non-LTO `profile.ci` for non-release builds; set `GT_NATIVE_BUILD_LOCAL=1` to force local compilation).
