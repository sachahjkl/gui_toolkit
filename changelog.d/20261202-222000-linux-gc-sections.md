type: Changed

**Linux linker dead-code stripping (`-Wl,--gc-sections`)**: `toolbox.LINUX_LINK` now passes `-Wl,--gc-sections` alongside `-Wl,--allow-multiple-definition` so Linux binaries linking the all-features prebuilt `libgt_native.a` strip unused native crates just like MSVC `/OPT:REF` on Windows.
