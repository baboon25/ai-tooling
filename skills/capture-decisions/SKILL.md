---
name: "capture-decisions"
description: "Record architecture decisions from a conversation as ADR drafts, or review and accept existing drafts. Use when a design decision was made or changed, when the user asks to write, capture or record an ADR, or when ADR drafts are waiting for review."
---

# Capture decisions

Turns decisions made in a conversation into ADR drafts. A draft is a proposal: it becomes binding only when the user accepts it.

The same rules serve three modes: interactive capture, batch capture (run unattended on a transcript), and accepting drafts.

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

When in doubt, write nothing. A missing record costs a question later; an invented record is treated as binding.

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

Use `template.md` from this skill unchanged in structure.

- `summary`: one sentence stating the decision, usable as an index entry.
- `supersedes`: file names of records this one replaces, fully or in part; say which part in the text.
- `tags`, `load_when`: fill in only when the project defines a tag vocabulary and you have read it. Otherwise leave them empty; they are completed when the draft is accepted.
- Title: the decision itself ("Signer returns DER bytes, not a PEM string"), not the topic ("Signer output").
- File name: `<date>-<slug>.md`, slug in lower case with hyphens, derived from the title.

## Where things are

Read `.omp/adr-memory.json` in the project root. `adrDir` is the directory of accepted records; drafts go to `draftsDir`, or to `<adrDir>/drafts` if that key is absent. Never assume a path. If the file is missing, ask the user where records live.

## Interactive mode

Use when the user asks to capture a decision, or when you notice one being made.

1. List the decisions from the conversation that pass the test above. Show the list to the user as one line each and let them strike or add entries.
2. For each remaining entry, check the existing records and drafts for one that already covers it. If one does and the outcome is unchanged, drop the entry. If the outcome changed, the new record supersedes the old one.
3. If a reason or boundary is unclear, ask the user now rather than writing an open question.
4. Write each draft to the drafts directory and tell the user which files were written.

## Batch mode

Used by `extract.sh` on a transcript, without tools and without a user to ask.

Input: this file, `template.md`, `existing-adrs.txt` (one line per existing record and draft), and `transcript.md` (user and assistant text of a session; tool output is omitted).

Output, and nothing else:

- For each decision, one block:

  ```
  === ADR-DRAFT: <slug> ===
  <the complete draft, starting with the frontmatter>
  === END ADR-DRAFT ===
  ```

- If the transcript contains no decision worth a record, the single line `NO_DECISIONS`.

No preamble, no commentary, no code fences around the blocks. Whatever you could not establish from the transcript goes under "Open questions" in the draft. Expect most transcripts to yield no record or one.

## Accepting drafts

Use when the user wants to review drafts.

1. Show each draft with its open questions. The user accepts, edits or rejects it.
2. On reject: tell the user the file name so they can delete it; do not keep it under another name.
3. On accept:
   - resolve every open question with the user and remove the section,
   - complete `tags` and `load_when` if the project uses them,
   - set `status: accepted` in the frontmatter and `Status: Accepted` in the text,
   - move the file from the drafts directory to the ADR directory,
   - for every file in `supersedes` that is replaced in full: set its `status: superseded`, add `superseded_by: <new file>`, and change its status line to `Status: Superseded by [<new file>](<new file>)`. Change nothing else in the old record.
4. After the last accepted draft, run the `compress-adrs` skill if the project has it.

Show the user the planned changes to existing records before writing them.
