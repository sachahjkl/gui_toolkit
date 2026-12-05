# Agent skills

One skill teaches a coding agent to work with the toolkit. opencode and Claude Code load it when a task needs it.
The skill is a `SKILL.md` and the references it names: pages of this documentation,
copied when the skill is published.

| Skill | What it is for |
|---|---|
| `trame` | Building or changing a program on Trame: where state lives, work off the interface's thread, the tests, the changelog, and which page of this documentation to read for each subject. |

Its source is [skills/trame/SKILL.md](../skills/trame/SKILL.md).

## Install them in opencode

Add the site's catalog to `opencode.json`, in your project or in `~/.config/opencode/opencode.json`:

```json
{
	"skills": ["https://trame.froment.software/skills/"]
}
```

opencode downloads the skills from there. The catalog's version is the toolkit's last release: opencode downloads
them again after each release.

Or unpack `trame-skills.zip` from the [latest release](https://github.com/sachahjkl/gui_toolkit/releases/latest) into
`~/.config/opencode/skills`. It holds the folder `trame/`.

## Install them in Claude Code

Unpack `trame-skills.zip` into `~/.claude/skills` (all your projects), or into the `.claude/skills` folder of one project.

## Pin them to a version

The site's catalog is made from the toolkit's master branch, as the rest of the site. If your program pins an older
version of the toolkit, unpack the `trame-skills.zip` of that release: its references are the documentation of that
version.

## Make them

`./build/trame skills <out>` writes the catalog into `<out>`. `-zip:<file>` writes the zip, and `-check`
checks the skills without writing. `trame site_build` writes the catalog to the site's `skills/` folder, and `trame demos`
writes `trame-skills.zip` for the release. The reasons are in
[src/md/infrastructure/skills.md](../src/md/infrastructure/skills.md).
