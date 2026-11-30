---
name: pr-review
description: "Recursively review a GitHub PR and its dependency chain. Two phases: discover the whole chain (relationship-aware — Requires vs Related), then review it bottom-to-top (prerequisites first), each node once. Reviews are durable, global, node-keyed artifacts reused across runs, invalidated and re-run PER AXIS and scoped to the increment since the last review; the traversal graph is ephemeral per run. Three axes (Standards, Spec, Threads) per node via named sub-agents. Use for a GitHub PR, stacked PR, or PR chain: 'review PR 735'. For a bare branch/diff, use code-review."
---

A PR review is a superset of a diff review. The hard parts are (a) not
re-reviewing a node across runs, (b) reviewing each node ONCE in the right order,
and (c) not re-reviewing what did not change. So reviews are durable and global,
invalidation is per-axis, re-review scope is the increment since the last review,
the traversal graph is ephemeral, and discovery is separated from reviewing.

**Stores**
- **Durable reviews (global, node-keyed):** `.omp/pr-review/reviews/<id>.md` plus a
  sibling `.omp/pr-review/reviews/<id>.sig.json` (the PER-AXIS signatures it was
  reviewed at). ONE review per PR/issue number, reused by ANY root or run. Source
  of truth for reviews and the cross-run dedup.
- **Run directory:** `.omp/pr-review/.runs/<root>-<timestamp>/` holds this run's
  `aggregate.md` (the human-readable report), `graph.json` (nodes, classified edges,
  states, and the visited-set — loop-safety as a deterministic file check, never recall),
  and `worktrees/` (checkout scratch, kept for backtracing until this run is archived). `graph.json` and `worktrees/`
  are scratch; `aggregate.md` is the report to keep.
- **Archive (superseded runs):** when a new run starts for a root, its PRIOR run directory
  is moved whole from `.runs/` to `.omp/pr-review/archive/<root>-<timestamp>/` (see Phase 1,
  step 1). So `.runs/` holds the current run per root and `archive/` the old ones, each with
  its own `aggregate.md` — re-reviews never lose the old report. The per-node `reviews/<id>.md`
  are the living, reused source of truth and never move.

Sub-agents are leaf workers; the orchestrator owns all traversal and both stores,
and never passes a model argument (per-call model is off).

## Phase 1 — Discover (no reviews)
1. Resolve the root PR. Before creating this run's directory, archive any existing
   `.omp/pr-review/.runs/<root>-*` directory for THIS root: FIRST remove its git worktrees
   (`git worktree remove --force <dir>` for each under it, then `git worktree prune`) — a
   live worktree cannot be relocated with its directory — THEN move the now worktree-free
   directory to `.omp/pr-review/archive/` (keeping its name). So a re-review retains the
   prior report under `archive/`, `.runs/` holds only the current run, and the prior run's
   checkouts are cleaned exactly at archive time. Then create
   `.omp/pr-review/.runs/<root>-<timestamp>/` and the run-graph with the root as the only
   undiscovered node.
2. BFS: while a node is undiscovered, dispatch **chain-discovery** for it. It
   returns the node's facts + CLASSIFIED edges (dependency vs context).
3. For each edge, canonicalise the target to its number; if not already a node in
   the run-graph, add it (file-key check = loop guard). Record edge class, **kind**,
   and direction. Kind (`base-ancestry`/`split-from`/`requires`/`related`/
   `originating-issue`) is what tells a *structural* prerequisite from a loose one —
   carry it through; do not flatten it away.
4. Assign role and status — two SEPARATE axes:
   - **Role.** Issues and `context` targets are `context-only`. `dependency` targets
     and the root are **review targets**.
   - **Status.** draft or checks-failing demotes a node to `context-only` — EXCEPT a
     STRUCTURAL prerequisite (`base-ancestry` or `split-from`), which stays a review
     target and only carries the flag: you cannot review the dependent without it,
     because its code is physically part of the dependent's base. A `requires` edge is
     NOT structural (the target's code lives in a separate PR), so draft/failing MAY
     demote it to `context-only` like any separate PR.
5. When nothing is undiscovered, compute the **review order**:
   - Hard order: topological sort over `dependency` edges — prerequisites/leaves
     FIRST, dependents last (bottom-to-top).
   - A `dependency` cycle (e.g. cross-repo mutual "Requires") is tolerated: review
     both, order arbitrary. Record it in the graph so the aggregate can say so.
   - `context` nodes and issues are NOT in the order; they are spec/context inputs.

## Phase 2 — Review all nodes in parallel (each node once)
For every PR node, in no particular order. A node's review is standalone: it never
sees another node's review.

### 2.1 Per-axis signatures
A monolithic signature re-runs three axes when one input moved, which is the dominant
cost of a repeat run. Compute and store ONE signature per axis; each axis is reused or
re-run independently.

`reviews/<id>.sig.json`:
```json
{
  "created": "<ISO8601 of the first review of this node>",
  "updated": "<ISO8601 of the last change to reviews/<id>.md>",
  "axes": {
    "standards": { "head": "<sha>", "base": "<sha>", "ranAt": "<ISO8601>", "scope": "full|incremental since <sha>" },
    "spec":      { "head": "<sha>", "base": "<sha>", "issueUpdatedAt": "<ISO8601>", "ranAt": "<ISO8601>", "scope": "..." },
    "threads":   { "snapshot": [ { "id": "<thread id>", "lastCommentId": "<id>", "resolved": false } ],
                   "ranAt": "<ISO8601>" }
  },
  "checksExecuted": true,
  "threadSource": "<...>",
  "threadQueryStatus": "ok|unknown"
}
```
Invalidation inputs, and NOTHING else:
- **standards** — head; base only when the diff basis moved.
- **spec** — head, base, originating-issue `updatedAt`.
- **threads** — the thread snapshot: the set of thread ids with their last comment ids
  and resolved flags, as `chain-discovery` reports it. Compare element-wise, never by
  count: a count misses an edited comment, a resolve-flip, and an add plus a delete
  that cancel out.

So a new review comment re-runs `threads` alone; a push re-runs `standards` and `spec`
but not `threads`; an edited originating issue re-runs `spec` alone.

Reuse rule per axis: `reviews/<id>.md` exists AND that axis's stored signature matches
the current one in EVERY field → reuse that axis's section verbatim, skip its reviewer.
Any mismatch → re-run that axis, scoped per 2.2.
Exception (unchanged): an axis whose Checks report `not executed: not checked out` is
NOT reused when the node can now be checked out locally (see 2.4) — re-run it so checks
run in its worktree.

### 2.2 Incremental scope
Re-running an axis does NOT mean re-reviewing the whole diff. Decide the scope per axis
before dispatching, and pass it in the task context in the exact words the reviewers
expect: `full` or `incremental since <sha>`.

- **Full** when there is no stored review for that axis, OR the base moved, OR the
  stored head is not an ancestor of the current head
  (`git merge-base --is-ancestor <stored-head> <current-head>` fails — the branch was
  rebased or force-pushed, so a `stored-head..head` range is meaningless), OR the user
  asked for a full review. Expect `full` often on a stacked chain: rebasing the stack
  rewrites every head above the change.
- **Incremental** otherwise. Pass the reviewer:
  - the increment: `git diff <stored-head>...<current-head>` and
    `git log <stored-head>..<current-head> --oneline`;
  - the node's full diff command, as context only;
  - the carried-forward findings from `reviews/<id>.md` for that axis, verbatim.
  The reviewer's own prompt says what to do with each; do not restate it here.
- **Threads incremental:** pass the stored snapshot. The reviewer inspects only threads
  that are new, have replies after the stored `lastCommentId`, or whose resolved flag
  changed, and carries the rest forward.

Record the chosen mode per axis in the run-graph and in `sig.json`, so the aggregate
can report it.

### 2.3 Context-only nodes / issues
No reviewers; just make their content available to dependents.

### 2.4 Check out each review target (git worktree)
So the `standards-reviewer` gate passes and CI checks actually run against the PR code.
The orchestrator owns the worktrees; sub-agents never check out, fetch, or reset.
- Base the worktrees under this run's dir: `.omp/pr-review/.runs/<root>-<timestamp>/worktrees/<id>/`.
- For a node in THIS repository (same base repo, incl. fork PRs), fetch the PR head ref
  and add a detached worktree pinned to the reviewed head commit:
  `git fetch origin pull/<n>/head` then
  `git worktree add --detach .omp/pr-review/.runs/<root>-<timestamp>/worktrees/<id> <head-sha>`.
  This isolates the checkout from the main working tree, so unrelated user changes and
  other nodes' checkouts never collide. `git rev-parse HEAD` inside the worktree then
  equals the reviewed head, so the reviewer's gate runs checks.
- Skip the worktree for a node where NO axis needs a re-run, and for a node whose code
  lives in a DIFFERENT repository (cross-repo `dependency`) — the latter reports
  `not executed: not checked out`.
- Record each node's worktree path in the run graph. Do NOT remove the worktrees at the
  end of the run — keep them so the current run's reviewed checkouts stay inspectable for
  backtracing. They are removed only when this run is superseded and archived (Phase 1
  step 1), because a live git worktree cannot be relocated with its run directory.
- **Pass a check budget.** Name a wall-clock cap for checks in the
  `standards-reviewer`'s task context (default 300s per command). Its prompt bounds each
  command itself and reports an expiry as `never executed (timed out after <n>s)`.
  Still kill a sub-agent that overruns the budget as a whole, and record the axis as
  partial in the review header rather than treating it as clean.

### 2.5 Dispatch
Dispatch `standards-reviewer`, `spec-reviewer`, `threads-reviewer` for exactly the AXES
that need a re-run, across ALL nodes, in the SAME step (parallel across nodes and axes),
each with only its own node's task context plus its scope from 2.2. Pass the node's
worktree path to the `standards-reviewer` so it runs git and CI checks there; for a node
with no worktree (cross-repo), tell it so its checks report `not executed: not checked out`.

The `spec-reviewer` also returns a **Footprint** (its prompt specifies the shape): the
neutral interface/assumption/file facts Phase 3 cross-checks nodes against. A node whose
`spec` axis is reused keeps its stored Footprint.

If the node carries a draft/checks-failing annotation (a structural prerequisite reviewed
though not green), head its review with that flag and mark its findings provisional.

Write `reviews/<id>.md` + `reviews/<id>.sig.json`. The Footprint goes into
`reviews/<id>.md` as its own `## Footprint` section. Keep each finding's
`[<path>:<lines>](<permalink>)` link from the reviewers intact — never flatten a finding
to a plain `path:line` without its link.

### 2.6 Review document header (dates and provenance)
Every `reviews/<id>.md` opens with a header, so a reader knows what the document is and
how old each part of it is:
```
# #<id> — <title>
Created: <YYYY-MM-DD HH:MM> · Updated: <YYYY-MM-DD HH:MM>
Reviewed at: <short-sha> (<commit date>) · base <base-ref> @ <short-sha>
Axes: Standards <YYYY-MM-DD · full|incremental since <short-sha>|reused from YYYY-MM-DD> ·
      Spec <…> · Threads <…>
Checks: <executed | not executed: … | partial: …>
```
Keep a `## Changelog` section at the end: one dated line per run that changed this
document, naming which axes re-ran and what changed (findings added, dropped as fixed,
re-anchored). Never rewrite history there.

### 2.7 Reconcile findings with threads (orchestrator, after all axes return)
Match every Standards/Spec finding against the thread snapshot — same path with
overlapping lines, or the same subject for top-level reviews without a line anchor.
Never match on path alone.

On a match, assign the finding a **state**. The state decides formatting and whether the
finding counts in the roll-up. Take the inputs from the `threads-reviewer`'s own
classification; never from the GitHub UI's resolved flag alone:

- **open** — no matching thread, or a matching thread the reviewer classified OPEN or
  INFORMATIONAL with no author rationale. Normal formatting. Counts in the roll-up.
- **answered** — the thread is still OPEN or INFORMATIONAL, but the author replied with
  a rationale (the reviewer reports it as `Author: replied` plus a gist). Strike the
  claim, keep the rationale readable. Does NOT count as bug/nit/suggestion/question in
  the roll-up; counted separately as `answered`.
  EXCEPT `blocker` and `security`, which stay in the roll-up even when answered, marked
  `(answered)`. An author's rationale is not a merge gate, and a dismissed security
  finding must stay countable.
- **resolved** — the reviewer classified the thread RESOLVED BY DIFF and cited the hunk
  that resolves it. Struck through, excluded from the roll-up, retained in the document.
  A thread merely marked resolved in the UI is NOT this state: the `threads-reviewer`
  treats an unaddressed UI-resolved thread as OPEN, and that judgement stands. Otherwise
  a finding could be cleared by a click.

Formatting. Strike the label, link and statement; leave the state note, the author gist
and the thread link unstruck, so the line stays readable at a glance:

```
**bug** [path:31-35](permalink) — Existing rows are treated as successful without
comparing requested and stored templates. Thread: [r9638777](link). Open.

~~**bug** [path:31-35](permalink) — Existing rows are treated as successful without
comparing requested and stored templates.~~
Answered: templates are immutable, tests and definitions deferred to #756.
Thread: [r9638777](link).
```

Append the mirror note `Independently found by <axis>` to the thread entry. A finding the
author has answered stays listed — struck and discounted, never dropped.

### 2.8 Thread-access preflight and fallback
Before accepting a `threads-reviewer` result, verify access with read-only `gh` calls in
the relevant authenticated context: `gh auth status`, `gh api --hostname <host> user`, and
the issue-comment, PR-review, PR-inline-comment, and GraphQL `reviewThreads` endpoints.
Determine `<host>` from the repository remote; do not set `GH_HOST` globally. The opaque
`pr://<id>/comments`, `pr://<id>/reviews`, and `pr://<id>/threads` readers MUST NOT be the
sole source of thread state.
- Successful HTTP responses with count `0` mean no threads.
- `401`, `403`, transport failure, or unavailable reader means `unknown`, NEVER zero. The
  orchestrator MUST retry the queries itself and pass an authenticated snapshot to
  `threads-reviewer` when a sub-agent lacks access.
- Record `threadSource` and `threadQueryStatus` in the ephemeral graph and `sig.json`.
- **Do the preflight ONCE, before Phase 2, and fail loudly.** Unverified thread access
  forbids reuse of the `threads` axis ONLY — it does not invalidate `standards` or `spec`,
  whose signatures contain no thread state. If thread access is unavailable, say so in the
  first line of the aggregate, review the other two axes, and do NOT silently escalate the
  run into a full re-review of the chain. An expired token must cost one axis, not the run.

No node's review depends on another node, so reviews run in parallel and are reusable by
their own per-axis signatures alone. Everything cross-node happens in Phase 3.

## Phase 3 — Aggregate (always fresh)
Over the chain's nodes (durable reviews, reused or fresh), in report order. Cross-node
results live only in the aggregate; never write them back into `reviews/<id>.md`.
- **Header:** run id, generated-at timestamp, the root's head sha, and — when thread
  access was unverified — that fact, first.
- **TL;DR first:** verdict + label roll-up (blocker/bug/security/nit/suggestion/question)
  + open-thread count. The roll-up counts distinct issues: a finding and the thread(s) it
  matches count once, under the more severe label. Report answered and resolved findings
  as their own counts, never inside the blocker/bug counts — e.g.
  `Needs work — 3 blockers, 6 bugs, 2 answered, 1 resolved, 11 open threads`.
  State how many findings were already raised.
- Per node `## <id> — Standards / Spec / Threads`; every code reference stays a
  `[<path>:<lines>](<permalink>)` link. Head each node section with its review's
  Created/Updated dates and, per axis, whether this run reused it or re-ran it and over
  what scope — so a reader can tell a fresh finding from one carried over.
- **Coverage:** a Spec "missing requirement" that another node in the chain implements
  (find it via that node's Footprint, then verify it in that node's code) → mark the
  finding "covered by #<other>" and leave it out of the roll-up; else it stays missing.
- **Cross-check:** compare the Footprints of all reviewed nodes pairwise. Candidates: an
  interface changed/removed in one node and assumed or used by another; an assumption no
  node in the chain satisfies; the same file or interface touched by two nodes with no
  dependency path between them. Verify each candidate against the actual code before
  reporting; report under `## Cross-PR` with a `[<path>:<lines>](<permalink>)` link for
  BOTH sides. Unverified candidates are listed as questions, never as bugs. Skip the
  pairwise pass for any pair whose BOTH Footprints are unchanged since the last run over
  the same node set, and carry its conclusions forward — name the carried-forward pairs.
- **Open threads:** list all OPEN; flag any no axis independently raised.
- Summary: nodes reviewed, axes reused vs re-run, context-only, worst issue per axis,
  total open threads.
Write the aggregate to `.omp/pr-review/.runs/<root>-<timestamp>/aggregate.md` with its
generated-at date in the header, and tell the user that path at the end — that is the report
to read. The prior run of this root is already under `.omp/pr-review/archive/` (moved at
Phase 1 step 1), so re-reviews keep the old report without losing the new one.

## Verification & limits
Sub-agents never edit source files, and never check out, fetch, or reset — the
orchestrator checks each review target into its own git worktree (2.4) so the
`standards-reviewer` runs tests and CI checks against the PR code. The only node whose
checks do not run is one whose code lives in a different repository (no worktree
possible); state which.

Reuse is conservative per axis (re-runs that axis on any change to ITS inputs) and scope
is conservative on rewritten history (rebase or force-push ⇒ full). Incremental scope
trades one known blind spot — a regression in a file the increment does not touch — for
cost; the caller check in the reviewers' prompts is what bounds it, and a full review
stays one word away in the task context. Node reviews are standalone, so a changed
dependency does not invalidate a dependent's review; all cross-node conclusions are
recomputed because Phase 3 always reruns fresh. The run-graph is ephemeral;
`reviews/<id>.md` are the durable artifacts.
