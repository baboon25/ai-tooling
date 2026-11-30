---
name: code-review
description: "Review the changes since a fixed point (commit, branch, tag, or merge-base) along two axes: Standards (does the code follow this repo's documented coding standards?) and Spec (does the code match what the originating issue/spec asked for?). Delegates each axis to a dedicated named sub-agent so they run in parallel on their own models, and reports them side by side. Use when the user wants to review a branch, a PR, work-in-progress changes, or asks to \"review since X\"."
---

Two-axis review of the diff between `HEAD` and a fixed point the user supplies:

- **Standards**: does the code conform to this repo's documented coding standards?
- **Spec**: does the code faithfully implement the originating issue / spec?

Each axis is delegated to a dedicated named sub-agent (`standards-reviewer`
and `spec-reviewer`). Those sub-agents carry their own system prompt and their
own model, so this skill does NOT embed review instructions or the smell
baseline — it only pins the diff, finds the spec, and dispatches.

## Process

### 1. Pin the fixed point

Whatever the user said is the fixed point (a commit SHA, branch name, tag,
`main`, `HEAD~5`, etc.). If they didn't specify one, ask for it.

Capture the diff command once: `git diff <fixed-point>...HEAD` (three-dot, so
the comparison is against the merge-base). Also note the commit list via
`git log <fixed-point>..HEAD --oneline`.

Before going further, confirm the fixed point resolves
(`git rev-parse <fixed-point>`) and the diff is non-empty. A bad ref or empty
diff should fail here, not inside the sub-agents.

### 2. Identify the spec source

Look for the originating spec, in this order:

1. Issue references in the commit messages (`#123`, `Closes #45`, etc.).
2. A path the user passed as an argument.
3. A spec file under `.docs/`, `specs/`, or `.scratch/` matching the branch or feature.
4. If nothing is found, ask the user where the spec is. If they say there isn't
   one, the Spec sub-agent will skip and report "no spec available".

### 3. Dispatch both sub-agents

Delegate both axes by invoking the two named sub-agents. Invoke them in the
same step so they run in parallel. Pass each ONLY the task context — never a
full review brief, because each sub-agent already carries its own instructions
and model.

**Do NOT pass a model argument when spawning these sub-agents.** Each one has
its own `model:` configured in its agent definition (standards-reviewer and
spec-reviewer). Overriding it here defeats the per-axis model routing. Omit the
model entirely and let the agent definition decide.

- Invoke the **standards-reviewer** sub-agent with: the diff command from
  step 1 and the commit list.
- Invoke the **spec-reviewer** sub-agent with: the diff command from step 1,
  the commit list, and the path or contents of the spec from step 2.

If the spec is missing, skip the spec-reviewer and note this in the report.

### 4. Aggregate

Present the two reports under `## Standards` and `## Spec` headings, verbatim
or lightly cleaned. Do NOT merge or rerank findings across axes — the two axes
are deliberately separate.

End with a one-line summary: total findings per axis, and the worst issue
within each axis (if any). Do not pick a single winner across axes.

### 5a. TL;DR first
Open the whole output with `## TL;DR`, before any per-node section:
- one-line verdict with a label roll-up, e.g. "Needs work — 1 blocker, 2 bugs, 1 open thread" or "Mergeable — nits only";
- the single highest-severity finding, with its permalink;
- total still-open threads.
A few lines, nothing more — it is the first thing read. The detailed
`## <PR> — Standards / Spec / Threads` sections follow unchanged.

All axes label findings from the shared set (blocker, bug, security, nit, suggestion, question, praise); the TL;DR rolls them up across the chain.“

## Why two axes

A change can pass one axis and fail the other:

- Code that follows every standard but implements the wrong thing →
  **Standards pass, Spec fail.**
- Code that does exactly what the issue asked but breaks the project's
  conventions → **Spec pass, Standards fail.**

Reporting them separately stops one axis from masking the other.