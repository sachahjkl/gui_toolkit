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

## The part vt: libghostty-vt

`gt:vt`'s emulation is Ghostty's, a Zig library: `tk build_native -features:vt` makes `libghostty-vt.a`
(`ghostty-vt-static.lib`) beside `gt_native` in `build/native` (tools/tk/native_vt.odin).

- **Its own library, not a part of gt_native.** Zig builds it, not cargo: one archive would tie a change of a crate to a
  rebuild of Ghostty, and the reverse. A program links both: Zig's `compiler_rt` and Rust's `compiler_builtins` define the
  same builtins. Linux takes them once already (`--allow-multiple-definition`). Windows does not: see the next point.
- **Windows: the Rust library loses the builtins libghostty-vt defines** (`toolbox.vt_dedup`, after the program's
  `prepare`, before every odin command of a program with `Feature.Vt`). LLVM writes these builtins in COFF as weak
  externals (`.weak.<symbol>.default` records): radlink refuses the second one (Error 024) and link.exe stops (LNK1227),
  `/FORCE:MULTIPLE` or not. The rule, Tower's (where it was found): a `compiler_builtins-*` member of the
  Rust library goes when one of its symbols is one of libghostty-vt's, constant pools (`__xmm@`, `__real@`...), weak
  aliases and `__imp_` aside. libghostty-vt keeps its `compiler_rt.obj`: one object of every builtin, which it needs
  (`__extendxftf2`) and which cannot be split. The libraries: the toolkit's `gt_native.lib` when the program links its
  Rust parts, else the program's own (`Link.rust_libs`, with `native_carried`).
  - **The archive is written by the toolbox**, not by `lib.exe /REMOVE`: no tool of MSVC's to find on the path, and the
    step and its test run on Linux too. Both linker members are written again (the first in big-endian, the second
    sorted by name), the long names kept as they are; an archive with members it does not know (`/<ECSYMBOLS>/`) is
    refused, not guessed.
  - **Every entry of the symbol table stays but those of the members taken out**, its member found by its offset and
    moved to where that member now starts. Never by its name: the members of an import library all bear the DLL's name
    (windows-sys's and std's short import objects, `__NULL_IMPORT_DESCRIPTOR`, `<dll>_NULL_THUNK_DATA`). By the name,
    0.380.1 pointed each of their symbols at the first member of that name, and radlink found no `__imp_ProcessPrng`.
    The second linker member must name as many symbols as the first, else the archive is refused.
  - **In place, once:** a library stripped has nothing left to strip; the next build finds it so and writes nothing.
    The library's stamp stays: what it was built from did not change.
  - **An executable that links the stripped library links libghostty-vt too**: the builtins taken out are there only.
    A program with `Feature.Vt` links `gt:vt` in what it builds; a part of it that links the Rust library alone (a
    thumbnail provider without `gt:vt`) would miss them, and links `gt:vt` or is built from another checkout.
  - **No `/FORCE:MULTIPLE` with `Feature.Vt`.** It covers only strong duplicates, and the builtins are the only
    duplicates of the two libraries; Tower links without it since the strip. Kept, it would hide a real duplicate
    and make link.exe warn that the image may not run (LNK4088). `Link.force_multiple` stays for a program that wants it.
- **Its stamp is its pin** (`VT_STAMP`: `ghostty <commit> zig <version> <target> ReleaseFast`): no source of it is in this
  repository to hash. A new commit or Zig is a new stamp.
- **The same four tiers**, with its own files: `GT_NATIVE_PREBUILT`'s `lib/libghostty-vt.a` and `lib/VT_STAMP`, then
  `build/native`, then the release archive `gt-vt-<os>-x64` (its `.sha256`, its `VT_STAMP`), then Zig in `build/vt`. A
  separate archive: a program that needs only one of the libraries downloads only that one, and each is checked by its
  own stamp.
- **Nix:** `.#vt` builds it from the same commit with Zig 0.17.0 pinned by its release's SHA-256 (nixpkgs 26.05 has no
  Zig 0.17); Ghostty's Zig packages are one fixed-output derivation. `.#native` joins `.#native-rust` and `.#vt`: one
  `GT_NATIVE_PREBUILT` serves both, and a change of one rebuilds only that one.
- **Linux release:** built on the runner, not in debian:bookworm: Zig targets `x86_64-linux-gnu` with its own glibc
  headers, so the archive does not depend on the build machine's glibc.

## Refused

- Skipping `STAMP` verification on downloaded archives: an unreleased edit to `native/` on a branch still carries the last released `ui.VERSION` and must never link a stale archive silently.
- Putting `.#native` inside `devShells.default`: developers editing `native/` locally would block on a sandboxed Nix Rust rebuild just to enter `nix develop`.
- Keeping fat LTO in CI/dev builds: fat LTO costs 10x wall-clock time on Windows for zero correctness benefit in tests.
- libghostty-vt inside `libgt_native.a` (a Rust crate that builds it through Zig): cargo would run Zig at each build of
  the crates, and the stamp of the Rust sources would say nothing of Ghostty's pin.
- Removing `compiler_rt.obj` from libghostty-vt instead of members of the Rust library: it is one object with every
  builtin, some of which (`__extendxftf2`) Rust's `compiler_builtins` does not define.
- A stripped copy beside the Rust library: the library's `foreign import` names one file, the same for every program
  of the checkout; a second file would need a second import chosen by a define.
- Zig from a second, unstable nixpkgs input: the flake keeps one nixpkgs; Zig's own release, pinned as `tk` pins it, is
  the same binary on every path.
