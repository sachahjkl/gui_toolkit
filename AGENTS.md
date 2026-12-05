# Trame

A native, immediate-mode GUI toolkit in Formula: Win32 and Direct3D 12 on Windows, X11 or Wayland and Vulkan on
Linux. The library's modules are in `src/` (a program passes `--collection trame=<toolkit>/src --collection vendor=<toolkit>/vendor`); the
examples, tests, tools and docs are beside it. The examples and the tests import the modules as a program does
(`#import "trame:ui"`, never `"../../src/ui"`); `run_tests` and `trame ci` pass them the collections. Twelve programs use it as their
`ext/gui_toolkit` submodule: papier, classeur, inspecteur, cliche, atelier, feuille, socle, plume, galerie, ardoise, Tower and Wren.

Read first: [README.md](README.md), [CONTRIBUTING.md](CONTRIBUTING.md) (a change, publishing a version),
[docs/getting-started.md](docs/getting-started.md) (where state lives, the pitfalls), [docs/testing.md](docs/testing.md).

## Intent

This project follows https://srcmd.org: the intent of a feature, a data model or an API is Markdown in `src/md`, near
the code. Read [src/md/README.md](src/md/README.md) first. Change the intent first, then the code and the tests; a change
of design changes its intent file in the same commit. Documentation for a program's author stays in `docs/`.

## Build and test

Every step is a command of `tools/trame` (the head of `tools/trame/main.fm` lists them), on Windows and Linux. Build `tools/trame` once:
`formula build --emit-obj --collection trame=src --collection vendor=vendor tools/trame -o build/trame.o && cc -no-pie build/trame.o -lm -ldl -lpthread -o build/trame && rm -f build/trame.o`
(on Windows, pass `--target windows` and link with `lld-link`, or run `build.bat`).

- `./build/trame build <example> [-debug]` builds an example. `build.bat` and `./build.sh` are its shortcuts.
- `./build/trame ci` runs what the CI checks on this system: `formula check` of every module and every tool, the examples, and the tests.
- Build `tools/run_tests` and run `./build/run_tests <name>` to run one test package. `./build/trame desktop_tests` runs the Linux backends on a
  virtual desktop.
- Linux: run `nix develop` first (`flake.nix`: the pinned Formula compiler, `clang`, `lld`, Rust, Mesa's lavapipe and the validation layer, the servers of the virtual desktops).

## Changelog

- `CHANGELOG.md` follows Keep a Changelog and semantic versioning. Never edit it, nor `src/ui/version.fm`: `trame release`
  writes them.
- A change a user of the toolkit can see is one fragment in `changelog.d/` (its README says the format), in the same
  commit as the change. `./build/changelog -check` checks the fragments and the file.

## Roadmap

[ROADMAP.md](ROADMAP.md), beside `CHANGELOG.md`, holds the planned work: the toolkit's own and every work that touches
several programs. No project keeps its plans in a global to-do file.

- Plain Markdown, no front matter: `# Roadmap`, then `## Now`, `## Next` and `## Later`, in this order, each a list.
  An optional `## Maybe` comes last: what may be done one day, the ways open and what each waits for.
- An entry starts with a bold summary, then one or two sentences on what it gives the user; its continuation lines are
  indented. No dates. If a design exists, the entry links its intent file in `src/md`.
- When a work is done, its entry goes in the same commit as its changelog fragment.
- `changelog.check` checks the format of a project's `ROADMAP.md`. Every program's changelog check and the toolkit's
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
- Modules import each other by relative paths. Platform code goes in files with a system suffix (`*_windows.fm`, `*_linux.fm`).
- Every new function has its documentation (`docs/`), its test and a changelog fragment (see Changelog).
- A new global needs a class in `tools/globals_allowed.txt`. Names and protocols fold by ASCII (`ascii.lower`); a Unicode fold
  is listed in `tools/unicode_case_allowed.txt`. The tests `tests/globals` and `tests/unicode_case` check both.
- A program's website shows, it does not explain: name, install line, screenshots, one-line cards ([docs/site.md](docs/site.md#less-text)).
- Automation is a command of `tools/trame`, never a shell, batch, PowerShell, Python or Node script.
- Comments and commit messages are in English. Comments say why.
- Commits: author and committer `sachahjkl <sacha@sacha.house>`, no attribution trailer, no session link.
- Work goes straight to `master`: commit, rebase on `origin/master`, push. The push's CI and Pages are the check. No
  branch for a change, no merge commit, no dispatched CI run. A newer push makes the older push's run useless: cancel
  it. Changes that come together go out in one push and one release.
- `trame release` follows a push whose CI and Pages are green. Never release over a red run.
