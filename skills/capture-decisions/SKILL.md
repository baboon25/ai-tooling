---
name: "capture-decisions"
description: "Record architecture decisions from a conversation as ADRs, without asking for sign-off. Use when a design decision was made or changed, or when the user asks to write, capture or record an ADR."
---

# Capture decisions

Turns decisions made in a conversation into accepted ADRs. Nobody signs them off: the rules below are the only gate, so follow them strictly. The project's version control is the undo button.

The same rules serve three modes: interactive capture, batch capture (run unattended on a transcript), and verification (an unattended second opinion on batch output).

## What is worth a record

Write a record only for a decision that someone working on the code later could plausibly break without knowing about it. That means a decision that

- chooses between real alternatives, where the losing alternative still looks reasonable from the outside, or
- sets a boundary, ownership or contract between components, or
- deliberately accepts a cost, limit or risk, or
- replaces or narrows an earlier decision.

Do not write a record for

- what the code already makes obvious (naming, formatting, a routine refactor),
- a plan, task list or progress report,
- an idea that was discussed but not decided,
- a bug fix that changes no decision,
- anything the listing of existing records already covers with the same outcome.

When in doubt, write nothing. A missing record costs a question later; an invented record is treated as binding, and no one reviews it before it is.

## Fidelity

A record states what was decided and why, as it was said. Follow these rules strictly:

- **Every sentence must be traceable to the conversation.** If you cannot point to where it was said, leave it out.
- **Never supply a reason that was not given.** If a decision was made without a stated reason, write the decision and put the missing reason under "Open questions".
- **A proposal by the assistant is not a decision.** It counts only if the user adopted it, and then only at the level they engaged with: "sounds good" confirms the direction, not every detail that was proposed with it.
- **Keep scope qualifiers exact.** "Not stored on X" is not "not exposed by Y". Do not widen or narrow a boundary.
- **Keep numbers and their conditions together.** A measurement without its setup is not a fact.
- **One decision per record.** Two decisions that could be reversed independently are two records.
- **Describe the decision, not the code.** Name a type, file or function only where the decision is about that exact thing. Implementation detail that will change with the next refactor does not belong in "Decision".

## Format

Use `template.md` from this skill unchanged in structure. Records are written as accepted.

- `summary`: one sentence stating the decision, usable as an index entry.
- `supersedes`: file names of existing accepted records this one replaces **in full**. Each of them is marked superseded automatically, so list a record here only if nothing in it remains in force.
- `amends`: file names of existing records this one replaces **in part**. Say in "Decision" which part. Amended records stay accepted.
- `tags`, `load_when`: fill in only when the project defines a tag vocabulary and you have read it. Otherwise leave them empty.
- Title: the decision itself ("Signer returns DER bytes, not a PEM string"), not the topic ("Signer output").
- File name: `<date>-<slug>.md`, slug in lower case with hyphens, derived from the title.
- "Open questions" stays in the accepted record: it tells later readers what the conversation left unsaid. Omit the section when there are none.

## Where things are

Read `.claude/adr-memory.json` (Claude Code) or `.omp/adr-memory.json` (omp) in the project root. `adrDir` is the directory of records. Never assume a path. If the file is missing, ask the user where records live.

## Interactive mode

Use when the user asks to capture a decision, or when you notice one being made.

1. List the decisions from the conversation that pass the test above.
2. For each, check the existing records for one that already covers it. If one does and the outcome is unchanged, drop the entry. If the outcome changed, the new record supersedes or amends the old one.
3. Write each record to the ADR directory. Do not ask for confirmation. If a reason or boundary is unclear, write it under "Open questions" instead of asking.
4. For every file in `supersedes`: set its `status: superseded`, add `superseded_by: <new file>`, and change its status line to `Status: Superseded by [<new file>](<new file>)`. Change nothing else in the old record.
5. Run the `compress-adrs` skill if the project has it.
6. Tell the user in one line per record which files were written or changed.

## Batch mode

Used by `extract.sh` on a transcript, without tools and without a user to ask.

Input: this file, `template.md`, `existing-adrs.txt` (one line per existing record), and `transcript.md` (user and assistant text of a session; tool output is omitted).

Output, and nothing else:

- For each decision, one block:

  ```
  === ADR: <slug> ===
  <the complete record, starting with the frontmatter>
  === END ADR ===
  ```

- If the transcript contains no decision worth a record, the single line `NO_DECISIONS`.

No preamble, no commentary, no code fences around the blocks. Whatever you could not establish from the transcript goes under "Open questions" in the record. Expect most transcripts to yield no record or one. `supersedes` and `amends` may name only files from `existing-adrs.txt`.

## Verification mode

Used by `extract.sh` after batch mode, without tools. It replaces the human sign-off, so judge each record as a reviewer who will be blamed for anything invented.

Input: this file, `existing-adrs.txt`, `transcript.md`, and `candidates.md` (the records batch mode produced, each between `=== ADR: <slug> ===` and `=== END ADR ===`).

For each record, check it against "What is worth a record" and "Fidelity", using `transcript.md` as the only source of truth:

- Is it a decision the user made or adopted, not a proposal or an open idea?
- Can every sentence be traced to the transcript? Is any reason, number or boundary added, widened or narrowed?
- Is it already covered by an existing record with the same outcome?
- Does every file in `supersedes` really stop being in force in full? If only part of it does, the record is wrong.

Output one line per record, and nothing else:

```
KEEP <slug>
DROP <slug>: <one-line reason>
```

Drop a record if any check fails. Do not repair records; a dropped decision is captured again the next time it comes up.
