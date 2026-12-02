# Native library caching and distribution

The toolkit's Rust static library (`native/gt` -> `gt_native.lib` on Windows, `libgt_native.a` on Linux) bundles text shaping, Mermaid, AccessKit (Windows), WebP, PDF, file search, and JPEG decoding. Cold fat-LTO builds take 7 minutes on Linux and 20 minutes on Windows, so every build path avoids compiling Rust unless `native/` actually changed.

## Source stamp

The canonical source stamp (`native_source_stamp`, `STAMP`) is the SHA-256 of every `src/**`, `Cargo.toml`, and `Cargo.lock` across the eight crates under `native/` (sorted by path) followed by the OS default feature list (`NATIVE_DEFAULT`). Because it excludes `tools/tk/native.odin` and machine paths, the same 64-hex stamp is produced by:

- `flake.nix` (`packages.x86_64-linux.native`, restricted to `./native` via `lib.fileset`)
- `tk native_package` (GitHub Release archives)
- `tk build_native` on any developer or CI machine

Because `gt_native` is a static archive, an archive compiled with all OS default features satisfies any downstream program that requests a subset (`-features:text,mermaid`), since the linker pulls only referenced symbols.

## Four-tier resolution (`tk build_native`)

1. **`GT_NATIVE_PREBUILT`**: If set (e.g. a Nix store path from `nix build .#native`) and its `STAMP` matches the current `native/` source stamp, copy its archive into `build/native/` and write `STAMP`.
2. **Local `build/native/`**: If the existing library and `STAMP` match the current sources (and requested profile), skip compilation.
3. **GitHub Release auto-fetch**: Unless `-force`, `GT_NATIVE_BUILD_LOCAL=1`, or an explicit non-release `-profile:` is passed, fetch `gt-native-<os>-x64.<ext>.sha256` and `gt-native-<os>-x64.<ext>` from the release tagged `v<ui.VERSION>`. Verify the archive SHA-256, extract into a temporary directory, and verify that the extracted `STAMP` equals the local source stamp. Any mismatch (including local or unreleased edits to `native/`), network error, or 404 falls through to Cargo with zero stale-binary risk.
4. **Local `cargo build`**: Compile locally with `--release` (fat LTO, `codegen-units = 1` for shipping releases) or `--profile ci` (`lto = false`, `codegen-units = 16` for CI and non-release development builds via `-profile:ci` / `-fallback-profile:ci` / `GT_NATIVE_PROFILE=ci`). On Windows, `llvm-nm --defined-only -A` locates every archive member defining `rust_eh_personality` so symbol renaming works both with and without fat LTO.

## Release archives and glibc floor

- **Windows**: `release.yml` builds `gt-native-windows-x64.zip` (`gt_native.lib` + `STAMP`) and `.sha256` with `GT_NATIVE_BUILD_LOCAL=1` and full release fat LTO.
- **Linux**: `release.yml` compiles `libgt_native.a` inside `debian:bookworm` (glibc 2.36) so the static archive links on Ubuntu 22.04+, Debian 12+, NixOS, Arch, and Fedora without newer glibc symbol dependencies, then packages `gt-native-linux-x64.tar.gz` (`libgt_native.a` + `STAMP`) and `.sha256`.
- **Nix**: `ci.yml` builds and pushes `.#odin`, `.#shokado`, `.#native`, `.#test-fonts`, and `devShells.default` to `https://cache.froment.software` so Nix flakes reuse exact store paths without building Rust.

## Refused

- Skipping `STAMP` verification on downloaded archives: an unreleased edit to `native/` on a branch still carries the last released `ui.VERSION` and must never link a stale archive silently.
- Putting `.#native` inside `devShells.default`: developers editing `native/` locally would block on a sandboxed Nix Rust rebuild just to enter `nix develop`.
- Keeping fat LTO in CI/dev builds: fat LTO costs 10x wall-clock time on Windows for zero correctness benefit in tests.
