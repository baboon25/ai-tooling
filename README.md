# ai-tooling

## Install without cloning

Run the installer from the repository where the tools should be installed. It
downloads the files directly from GitHub and does not clone this repository.

Interactive:

```sh
curl -fsSL https://raw.githubusercontent.com/baboon25/ai-tooling/main/install.sh | sh
```

Select a harness explicitly in non-interactive environments:

```sh
curl -fsSL https://raw.githubusercontent.com/baboon25/ai-tooling/main/install.sh | sh -s -- omp
curl -fsSL https://raw.githubusercontent.com/baboon25/ai-tooling/main/install.sh | sh -s -- claude
```

Use `--dry-run` to inspect destinations and `--force` to overwrite an existing
file that differs from the downloaded version. The default destination is the
current working directory; set `AI_TOOLING_PROJECT_ROOT` to target another
repository explicitly.

### Destinations

- **OMP:** `.omp/agents`, `.omp/skills`, `.omp/hooks` (every file under the
  repository's `hooks/`), and `.omp/adr-memory.json` (only if the project has
  none yet; an existing one is never overwritten, even with `--force`).
- **Claude Code:** `.claude/agents` and `.claude/skills`.

Claude Code agent frontmatter is adapted during installation: OMP model routing
is omitted and OMP tool names are converted to Claude Code tool names. Skills are
shared unchanged because they use the Agent Skills `SKILL.md` layout.

The repository's `hooks/post/adr-capture.ts` is an OMP extension and is not
installed for Claude Code; installing it as a Claude command hook would not make
it executable. ADR capture for OMP is configured through
`<project>/.omp/adr-memory.json`; the installed default writes ADRs to
`.docs/adr`. Edit `adrDir` there if the project keeps ADRs elsewhere.

ADR capture runs without sign-off. At compaction, session switch and shutdown
the hook queues the new part of the conversation; `extract.sh` then has one
model run propose records and a second run check each one against the
transcript. Records that pass are written as accepted, records they fully
replace are marked superseded, and `GUIDELINES.md` is regenerated. The next
session start lists what was recorded; use version control to undo a record.