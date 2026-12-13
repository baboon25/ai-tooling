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

- **OMP:** `.omp/agents`, `.omp/skills`, `.omp/hooks` (from the repository's
  `hooks/omp/`), and `.omp/adr-memory.json`.
- **Claude Code:** `.claude/agents`, `.claude/skills`, `.claude/rules`,
  `.claude/hooks` (from `hooks/claude/`), and `.claude/adr-memory.json`. The
  hook entries of `hooks/claude/settings.json` are merged into
  `.claude/settings.json`; existing settings are kept. This step needs `python3`.

`adr-memory.json` is copied only if the project has none yet; an existing one is
never overwritten, even with `--force`.

Claude Code agent frontmatter is adapted during installation: OMP model routing
is omitted and OMP tool names are converted to Claude Code tool names. Skills are
shared unchanged because they use the Agent Skills `SKILL.md` layout.

ADR capture is configured through `adr-memory.json` in `.omp/` or `.claude/`;
the installed default writes ADRs to `.docs/adr`. Edit `adrDir` there if the
project keeps ADRs elsewhere. Without that file the hooks do nothing.

ADR capture runs without sign-off. At compaction and at the end of a session
(omp also on session switch) the hook queues the new part of the conversation;
`extract.sh` then has one model run propose records and a second run check
each one against the transcript. Records that pass are written as accepted, records they fully
replace are marked superseded, and `GUIDELINES.md` is regenerated. The next
session start lists what was recorded; use version control to undo a record.