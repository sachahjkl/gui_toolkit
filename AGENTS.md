# gui_toolkit

A native, immediate-mode GUI toolkit written in Formula: Win32 and Direct3D 12 on Windows, X11 or Wayland and Vulkan on
Linux, and Modus compositor modules on Modus. The library's packages are in `src/` (a program's collection points there:
`--collection gt=<toolkit>/src`); the examples, tests, tools and docs are beside it. The examples and the tests import
the packages as a program does (`import "gt:ui"`, never `"../../src/ui"`). Twelve programs use it as their
`ext/gui_toolkit` submodule: papier, classeur, inspecteur, cliche, atelier, feuille, socle, plume, galerie, ardoise, Tower and Wren.

Read first: [README.md](README.md), [CONTRIBUTING.md](CONTRIBUTING.md) (a change, publishing a version),
[docs/getting-started.md](docs/getting-started.md) (where state lives, the pitfalls), [docs/testing.md](docs/testing.md).

## Intent

This project follows https://srcmd.org: the intent of a feature, a data model or an API is Markdown in `src/md`, near
the code. Read [src/md/README.md](src/md/README.md) first. Change the intent first, then the code and the tests; a change
of design changes its intent file in the same commit. Documentation for a program's author stays in `docs/`.

## Build and test

Every step is a command of `tools/tk` (the head of `tools/tk/main.fm` lists them), on Windows and Linux:

- `./build.sh build <example> [-release] [-target:linux|windows|modus]` (or `build.bat`) builds an example via `tools/tk`.
- `tk ci` runs what CI checks: `formula check` of every package, every test suite, Modus Layer 1 `.module` builds, changelog, docs, and examples.
- `tk test [suite] [-release]` runs one or all Formula test suites.
- `tk site build site _site` builds and verifies the static website and all internal links.
- Linux: `nix develop` first (`flake.nix`: pinned Formula compiler, `tk`, Shokado, Rust for optional `native/gt`, Mesa's lavapipe and Vulkan validation layer, virtual desktop tools).

## Changelog

- `CHANGELOG.md` follows Keep a Changelog and semantic versioning. Never edit it, nor `src/ui/version.fm`: `tk release`
  writes them.
- A change a user of the toolkit can see is one fragment in `changelog.d/` (its README says the format), in the same
  commit as the change. `tk changelog check` checks the fragments, `CHANGELOG.md`, and `ROADMAP.md`.

## Roadmap

[ROADMAP.md](ROADMAP.md), beside `CHANGELOG.md`, holds the planned work: the toolkit's own and every work that touches
several programs. No project keeps its plans in a global to-do file.

- Plain Markdown, no front matter: `# Roadmap`, then `## Now`, `## Next` and `## Later`, in this order, each a list.
  An optional `## Maybe` comes last: what may be done one day, the ways open and what each waits for.
- An entry starts with a bold summary, then one or two sentences on what it gives the user; its continuation lines are
  indented. No dates. If a design exists, the entry links its intent file in `src/md`.
- When a work is done, its entry goes in the same commit as its changelog fragment.
- `gt:changelog` checks the format of a project's `ROADMAP.md`. Every program's changelog check and the toolkit's
  release run it, so a program without a roadmap fails its check.

## Key prompts

Apply these to every task, before you write code:

- "Exercise abstract thinking when considering this task."
- "Reduce this problem to its irreducible constraints and rebuild it from zero."
- "What would a principal architect immediately rewrite before even starting this?"
- "Design the single test that breaks this design on day one."
- "What higher-level abstraction would make this entire problem disappear?"
- "Find all of the implicit state machines in my app."

## Rules

- What more than one program needs goes here, generic and configurable; a program keeps its own words and layout.
- Packages import each other via the `gt` collection (`gt:base`, `gt:ui`, ...). Platform code goes in files with a system suffix (`*_windows.fm`, `*_linux.fm`, `*_modus.fm`, `*_headless.fm`).
- Use strong domain types in Formula APIs: give every ID, handle, channel, serial, and opaque token a `distinct` type (`Channel :: distinct u32`, `Serial :: distinct u64`, `Node_Id :: distinct u64`); use typed `enum`s for status, error, and kind fields (never pair a raw status integer with a redundant `ok: bool`); use `bit_set` for flag masks instead of raw integers. Only raw C/OS wire structs use primitive ABI fields.
- Every new function has its documentation (`docs/`), its test and a changelog fragment (see Changelog).
- A program's website shows, it does not explain: name, install line, screenshots, one-line cards ([docs/site.md](docs/site.md#less-text)).
- Automation is a command of `tools/tk`, never a shell, batch, PowerShell, Python or Node script.
- Comments and commit messages are in English. Comments say why.
- Commits: author and committer `sachahjkl <sacha@sacha.house>`, no attribution trailer, no session link.
- Work goes straight to `master`: commit, rebase on `origin/master`, push. The push's CI and Pages are the check. No
  branch for a change, no merge commit, no dispatched CI run. A newer push makes the older push's run useless: cancel
  it. Changes that come together go out in one push and one release.
- `tk release` follows a push whose CI and Pages are green. Never release over a red run.
