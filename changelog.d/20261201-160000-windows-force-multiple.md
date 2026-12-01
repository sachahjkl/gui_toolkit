type: Added

**`toolbox.Link.force_multiple`**: a program that links two static libraries carrying their compiler's runtime (Rust's in the native library, Zig's in libghostty-vt) links on Windows, with `/FORCE:MULTIPLE`, as `--allow-multiple-definition` does on Linux. Off by default.
