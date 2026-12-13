---
name: "compress-adrs"
description: "Read the accepted ADRs of the project and synthesize their decisions into an updated GUIDELINES.md in the ADR directory. Use after an ADR was accepted, superseded or changed."
---

## Where things are

Read `.claude/adr-memory.json` (Claude Code) or `.omp/adr-memory.json` (omp) in the project root. `adrDir` is the ADR directory; `GUIDELINES.md` lives in it. Never assume a path. In batch mode there is no configuration to read: the ADR files are attached.

## Steps

1. List all files directly in the ADR directory matching `YYYY-MM-DD-*.md`.
2. Determine each ADR's status from the file itself: the `status` field of its frontmatter if it has one, otherwise its `Status:` line. Copy it; never decide it.
3. Check the statuses before reading further. Stop and report to the user, without writing anything, if
   - an ADR's frontmatter `status` and its `Status:` line disagree,
   - an accepted ADR says in its text that it supersedes another ADR whose status is still accepted,
   - a superseded ADR names a replacement file that does not exist.

   These are errors in the records. Resolving them is the user's decision, not part of synthesis. In batch mode, print the single line `GUIDELINES_BLOCKED: <the error>` instead and nothing else.
4. Read each accepted ADR in chronological order. Do not use superseded or proposed ADRs as a source for guidelines.
5. Extract the core decision and its constraints from each accepted ADR.
6. Overwrite `GUIDELINES.md` with a synthesized set of guidelines. The format should be:
   - A brief intro paragraph stating the purpose of the file.
   - One section per architectural theme, grouping related decisions.
   - Each guideline as a concise, actionable rule derived from the ADR decisions.
   - A reference table at the bottom listing each ADR file, its date, title, and status, with the status exactly as determined in step 2.

## Batch mode

Used by the capture-decisions `extract.sh` after it records new ADRs, without tools and without a user to ask. The ADR files are attached; treat them as the content of the ADR directory and run the steps above on them. Instead of writing `GUIDELINES.md`, print its complete content, and nothing else, as

```
=== GUIDELINES ===
<the complete file>
=== END GUIDELINES ===
```

No preamble, no commentary, no code fences around the block.

## Fidelity constraints

"Synthesize" means reword and group — never infer, extrapolate, or compose. Follow these rules strictly:

- **Every guideline must be traceable to a single source ADR.** If you cannot point to one ADR that states a claim, do not write it. Do not combine a premise from ADR A with a premise from ADR B to produce a new conclusion neither one states — that is the most common failure and it silently manufactures binding rules no one decided.
- **Do not reattach a claim's phrasing to a different subject.** A statement like "X does not appear on the public `api.Foo` type" applies only to the exact X its source ADR names. Never reuse that shape for a different field, type, or component because it "sounds like it fits."
- **Preserve scope qualifiers verbatim in meaning.** "Not stored on the CRD" is not the same as "not on the public API"; "internal type" is not the same as "absent from responses." Keep the ADR's actual boundary; do not widen or narrow it.
- **When two ADRs touch the same topic, represent each separately** rather than merging into one stronger statement.
- **Status is data, not a conclusion.** Whether an ADR is superseded is stated in that ADR's own status. Never mark an ADR as superseded because a later ADR appears to contradict or replace it; report it as in step 3 instead.
- **Prefer the ADR's own wording** for any constraint that names a specific type, field, file, or interface. Paraphrase prose freely, but do not paraphrase precise technical boundaries into something the ADR did not say.

The file must be written to stand alone as a persistent instruction — future sessions should be able to read only this file and understand the binding architectural decisions without needing to read all individual ADRs. Because sessions treat it as binding, an invented claim here is worse than an omitted one: when unsure whether an ADR supports a guideline, leave it out.
