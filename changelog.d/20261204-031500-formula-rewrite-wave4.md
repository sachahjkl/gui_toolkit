type: Added

**Pure-Formula Wave 4 (`src_fm/`, `flake.nix`, `tests_fm/test_wave4_vt_and_markdown.fm`)**: switches `gt:fsx.write_file_atomic` to portable `os.rename_file` and `os.set_file_mode`, wires native Win32 `CF_UNICODETEXT` clipboard and full mouse/wheel/keyboard/text/resize input into `gt:platform`, promotes the pure-Formula VT100/ANSI emulator into `gt:vt`, adds inline non-scrolling `gt:markdown.render_blocks` and per-row status lamps and badges on `gt:ui.tree_view`, and pins Formula `9e2b879` in `flake.nix` with `packages.tk_fm` and `checks.formula_tests`.
