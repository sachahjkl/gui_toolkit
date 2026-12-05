# Agent skills

Trame ships one agent skill that teaches coding agents how to build and modify Trame applications. OpenCode and Claude Code load this skill automatically when a task involves Trame.

The skill consists of a `SKILL.md` entry file and the documentation pages it references. Both are copied directly from the repository when the skill catalog is built so they stay synchronized with the codebase.

| Skill | Scope |
|---|---|
| `trame` | Building and modifying Formula applications on Trame: state ownership, off-thread tasks, headless session tests, changelog fragments, and a topic index of this documentation. |

The skill source lives in [skills/trame/SKILL.md](../skills/trame/SKILL.md).

## Install in OpenCode

Add the Trame skill catalog URL to `opencode.json` in your project or in `~/.config/opencode/opencode.json`:

```json
{
	"skills": ["https://trame.froment.software/skills/"]
}
```

OpenCode fetches the skill catalog from that URL and refreshes it whenever the toolkit release version changes.

Alternatively, download `trame-skills.zip` from the [latest release](https://github.com/sachahjkl/gui_toolkit/releases/latest) and unpack its `trame/` directory into `~/.config/opencode/skills`.

## Install in Claude Code

Download `trame-skills.zip` from the [latest release](https://github.com/sachahjkl/gui_toolkit/releases/latest) and unpack `trame/` into `~/.claude/skills` for all projects, or into `.claude/skills` inside one repository.

## Pin to a release version

The online catalog tracks the `master` branch of Trame. If your project pins an older release tag, unpack the `trame-skills.zip` attached to that GitHub release so the agent reads the exact documentation for your pinned version.

## Build and verify the skill catalog

- Run `./build/trame skills <out>` to write the OpenCode HTTP catalog (`index.json` and skill files) into `<out>`.
- Run `./build/trame skills -zip:<file>` to pack `trame-skills.zip` for offline installation.
- Run `./build/trame skills -check` to validate frontmatter and every referenced `docs/*.md` file without writing output.

`trame site_build` writes the catalog into `<out>/skills/`, and `trame demos` writes `trame-skills.zip` for GitHub Releases. See [src/md/infrastructure/skills.md](../src/md/infrastructure/skills.md) for the packaging design.
