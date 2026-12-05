type: Changed

**Migrated `gui_toolkit` from Odin to Formula**: all modules, examples, tests, tools, and apps now use `.fm` sources and the Formula compiler. Pass `--collection gt=src --collection vendor=vendor` when compiling against the toolkit. Build shortcuts (`build.sh`, `build.bat`), the Nix flake, and CI workflows now compile with `formula build --emit-obj` and link with `cc` or `lld-link`.
