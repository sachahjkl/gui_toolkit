# Contributing to Trame

## A change

- Every new function has its documentation (`docs/`), its test (`tests/`, [docs/testing.md](docs/testing.md)) and a CHANGELOG fragment.
- **A new global needs a class.** One window's or one app's state is a field of the struct that owns it (the Window, the
  Renderer, `ui.State`); a package-level variable is a table (`const`), a resource of the process (`process`: locked, atomic or
  bound to a thread the note names), a thread's (`thread`: `@(thread_local)`) or a test's (`test`), and gets its line in
  `tools/globals_allowed.txt` with why: `tests/globals` fails otherwise ([docs/getting-started.md](docs/getting-started.md), "Where state lives").
- **Every module's `#module` name matches its directory leaf name** (`log`, `crash`, `host`, `config`, `ui`): in
  Formula, `#import "trame:log"` binds by directory name, and a file that imports both `std:log` and `trame:log` can
  alias either locally (`tlog :: #import "trame:log"`).
  A name that only the toolkit uses (`ui`, `draw`, `font`, `render`, `platform`) stays plain.
- **Names and protocols fold by ASCII** (`ascii.lower`, `ascii.equal_fold`...); `strings.to_lower` / `to_upper` / `equal_fold`,
  which fold by Unicode, are for user text and display text, each call listed in `tools/unicode_case_allowed.txt` with why:
  `tests/unicode_case` fails otherwise.
- **CHANGELOG: one fragment per change in [changelog.d/](changelog.d/README.md)**, never an edit of `CHANGELOG.md`:

  ```
  changelog.d/20261026-143000-rich-paragraph.md
  ---------------------------------------------
  type: Added

  **`ui.rich_paragraph`**: mixed faces, code and links in one wrapping paragraph.
  ```

  `type` is `Added`, `Changed`, `Deprecated`, `Removed`, `Fixed` or `Security`; the text is the one entry, as it will read in the list.
  Build `tools/changelog` with `formula build --emit-obj --collection trame=src --collection vendor=vendor tools/changelog -o build/changelog.o && cc -no-pie build/changelog.o -lm -ldl -lpthread -o build/changelog` (or `--target windows` and `lld-link` on Windows).
  `./build/changelog -new -type:Added -subject:rich-paragraph "-text:..."` writes a fragment;
  `./build/changelog -check` (run by the CI) checks every fragment.
- **The version is not a branch's business**: `src/ui/version.fm` and the README's badge say the last published version
  until the next one is published. A branch that needs a new version says so (in its pull request: "minor" when it adds
  or changes API, "patch" otherwise); `./build/changelog -check` fails when `src/ui/version.fm` differs from the last
  section of `CHANGELOG.md`.

## Publishing a version

Build `tools/trame` (via `./build.sh` or `formula build --emit-obj --collection trame=src --collection vendor=vendor tools/trame`) and run `./build/trame release <patch|minor|major|x.y.z> "-summary:one-line summary"`, from any clean checkout (a branch,
a worktree, a detached HEAD), on Windows or Linux. It fetches origin, merges `master` in when HEAD lacks some of it and takes the next number after
the last tag (`release.publish`, [docs/release.md](docs/release.md)), then:

1. `./build/changelog -assemble -version:<version>` makes the `## [<version>] - <date>` section from the fragments
   (by type, newest first), writes the version in `src/ui/version.fm` and the README's badge, and deletes the fragments;
2. on Windows, the About picture (it shows the version) is taken again from fidget; elsewhere it stays;
3. it commits that as `<version>: <summary>`, tags it `v<version>` (annotated), pushes `master` and the tag at once
   (`--atomic`; when origin moved meanwhile, it starts again with the next number), and creates the GitHub release with the section as its notes (`./build/changelog -section -version:<version>`).
4. once the release is published, the Release workflow (`.github/workflows/release.yml`) builds the demo programs for
   Windows x64 from its tag and attaches them, one zip each; `./build/trame demos` builds the same zips locally
   (Windows), in `build/demos`. A manual run of the workflow with a tag attaches them to a release already out.

`-no-push` stops after the tag, to look at the commit first. Semantic versioning: while the version is `0.x`, a minor
bump can change the API.

`tests/changelog` tests `src/changelog` with the options of `tools/changelog` on a throwaway copy (malformed fragments, no fragment, two of
one subject, an assembled one left behind, a release, a hand-written `[Unreleased]` section).
