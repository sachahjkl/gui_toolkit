# Attribution

The architecture of `ui`, `draw`, `font` and `render` (box tree with keyed persistence, size kinds and the layout passes,
signals, tag-based themes, the SDF rect shader, the frame loop) is a port to Odin of the corresponding layers of the
[RAD Debugger](https://github.com/EpicGamesExt/raddebugger). No C code is copied; the design and algorithms are.

RAD Debugger is MIT licensed:

    Copyright (c) Epic Games Tools

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
    documentation files (the "Software"), to deal in the Software without restriction, including without limitation
    the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
    permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of
    the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
    THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
    TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

`src/ui/icons.ttf` (compiled into the exes) is the icon font from `raddebugger/data/`.

## Slug (text drawn from outlines)

`src/render/slug.bento` is derived from the reference shaders of the Slug algorithm by Eric Lengyel
(<https://github.com/EricLengyel/Slug>, commit `be3c13eb7d63f9e8aa5c583e42d92c374cb91d98`; the originals are kept,
with their licenses and SHA-256, in `src/font/slug_ref/`): the coverage function, the root solvers and the dynamic dilation
are his, adapted to this renderer's instances and transforms. The algorithm is described in "GPU-Centered Font
Rendering Directly from Glyph Outlines", Journal of Computer Graphics Techniques 6(2), 2017, and "A Decade of Slug"
(<https://terathon.com/blog/decade-slug.html>). The patent was dedicated to the public domain on 2026-03-17. The code
may be used freely for any purpose provided credit is given, as here. License (MIT, also available under Apache-2.0):

    Slug shader code Copyright (c) 2017 Eric Lengyel

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
    documentation files (the "Software"), to deal in the Software without restriction, including without limitation
    the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
    permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of
    the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
    THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
    TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

## Embedded fallback fonts

Compiled into the exes: Roboto when the Windows fonts (Segoe UI) are missing, e.g. under Wine; Paper Mono as the
monospace face of a program that gives none:

- `src/lucide/lucide.ttf`: Lucide, copyright (c) Lucide Icons and Contributors, ISC License (`src/lucide/LICENSE.txt`).
- `src/font/data/Roboto-Regular.ttf`: Roboto, font data copyright Google 2011, Apache License 2.0
  (`src/font/data/Roboto-LICENSE.txt`).
- `src/font/data/PaperMono.ttf`: Paper Mono, copyright 2025 The Paper-Mono.Git Project Authors, SIL Open Font License
  1.1 (`src/font/data/PaperMono-OFL.txt`).

## Emoji (optional, `font.set_emoji_source`)

- Noto Color Emoji (COLR v1), copyright Google, SIL Open Font License 1.1 (`src/font/data/NotoColorEmoji-OFL.txt`), is not part of
  this repository: `tools/trame fetch_emoji` fetches it (Google Fonts' build, pinned by commit and SHA-256) for programs that
  ship it. The COLR interpreter itself reads any COLR font.
- `src/font/emoji_data.odin` is generated from Unicode's `emoji-data.txt` (Unicode 18.0.0, Unicode License v3,
  <https://www.unicode.org/license.txt>).
- The color glyph test fonts of `tests/color_glyphs/data` keep their own licenses (see `data/README.txt`).

## Native text backend (optional, `-define:FONT_BACKEND=native`)

`native/text` (in `trame_native.lib`, linked statically; `src/font/backend_native.odin`) is the portable text backend used on
every platform in place of DirectWrite. It is built on, under their own licenses:

- [HarfRust](https://github.com/harfbuzz/harfrust) (`harfrust` 0.15.0), MIT, the shaper (a Rust port of HarfBuzz):
  OpenType features, kerning, ligatures, marks, Arabic joining, Indic reordering, mirroring.
- [Fontations](https://github.com/googlefonts/fontations) (`read-fonts` 0.46.0), MIT or Apache-2.0: reading faces,
  glyph metrics, outlines, coverage, variation axes and COLR / CPAL tables.
- [ICU4X](https://github.com/unicode-org/icu4x) (`icu_segmenter`, `icu_properties` 2.4.0), Unicode-3.0: UAX #14 line
  breaking with the Thai / Lao / Khmer / Myanmar dictionaries, and the bidi character property data.
- [unicode-bidi](https://github.com/servo/unicode-bidi) (`unicode-bidi` 0.3.18), MIT or Apache-2.0: the UAX #9
  bidirectional algorithm (embedding levels).
- [memmap2](https://github.com/RazrFalcon/memmap2-rs) (`memmap2` 0.9.8), MIT or Apache-2.0: memory-mapping font files.

Exact versions and SHA-256 are in `native/text/Cargo.lock` (the build runs `--locked`). See `docs/font-backend.md`.

## Accessibility adapter (optional, `-define:A11Y_ACCESSKIT=true`)

`native/a11y` (in `trame_native.lib`, linked statically) is built on [AccessKit](https://github.com/AccessKit/accesskit)
(`accesskit` 0.25.2, `accesskit_consumer` 0.39.2, `accesskit_windows` 0.35.2), MIT or Apache-2.0, and its dependencies:
the [windows](https://github.com/microsoft/windows-rs) crates 0.62 (MIT or Apache-2.0), `hashbrown` and `uuid` (MIT or
Apache-2.0), `foldhash` (Zlib), and the build-time crates `syn`, `quote`, `proc-macro2`, `static_assertions` (MIT or
Apache-2.0) and `unicode-ident` ((MIT or Apache-2.0) and Unicode-3.0). Exact versions and SHA-256 in
`native/a11y/Cargo.lock`.

## Shokado (shader compiler and standard library)

The renderer and application SPIR-V and DXIL blobs (`src/render/shaders/`, `src/ui/shaders/`, `tests/appshaders/shaders/`)
are compiled from Bento sources by Shokado 0.1.0-alpha (<https://shokado.org>), built from its source release by the flake or
fetched by `tools/trame fetch_shokado`. The compiler tools run at build time only, while each compiled shader blob links code from
Shokado's MIT-licensed standard library (`std.sbc`), which is embedded in executables with those blobs. Shokado is MIT licensed:

    Copyright © 2026 Dale Weiler

    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
    documentation files (the "Software"), to deal in the Software without restriction, including without limitation
    the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
    permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of
    the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
    THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
    TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.

Shokado's math library is ported from musl (MIT) and its half-precision arithmetic from Berkeley SoftFloat (3-clause BSD); its
COPYRIGHT file gives them.

## The Direct3D 12 runtime (embedded in every Windows program)

`tools/trame fetch_d3d12` fetches the Agility SDK's `D3D12Core.dll` (NuGet `Microsoft.Direct3D.D3D12` 1.620.2) and WARP's
`d3d10warp.dll` (NuGet `Microsoft.Direct3D.WARP` 1.0.22) into the toolkit's build folder, with each package's licence
(`D3D12/LICENSE-Agility-SDK.txt`, `LICENSE-WARP.txt`), and writes the zlib-compressed `D3D12/D3D12Core.dll.zlib` that every
Windows program embeds (`src/render/d12_agility.odin`) and extracts to the user's cache on first start. Passing `-debug` also
fetches `d3d12SDKLayers.dll`, which is development-only and must not be shipped to end users; `d3d10warp.dll` is only placed
beside test binaries and never shipped.

Both packages are governed by Microsoft Software License Terms, which carry end-user licence obligations: their
"distributable code" can be shipped only with an application that adds significant primary functionality, the licence
files must accompany the binaries, and end users must agree to terms that protect Microsoft and the code at least as
much as Microsoft's terms. A program ships the Agility SDK's licence (`LICENSE-Agility-SDK.txt`) with it.

