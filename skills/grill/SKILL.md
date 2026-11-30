---
name: grill
description: "Start a grill session: an interactive, round-by-round interrogation that pressure-tests a design, plan or idea before anything is built, grounded in the decision records. Use when the user wants to think a change through out loud, be challenged on a design, or 'grill' / 'pressure-test' an idea — NOT when they want a finished plan (that is the architect/plan mode)."
---

# Grill

Launches the `grill` agent for an interactive design interrogation. This skill
does exactly one thing: dispatch the agent and hand the user off to it. It does
**not** run the interview itself and does **not** answer the agent's questions.

## Steps
1. Take the subject to grill from the user's message. If they named none, ask in
   one line what they want to pressure-test, then continue.
2. **Dispatch the `grill` agent** with that subject as its task. Do NOT pass a
   model argument — the agent carries its own. Pass nothing else; the agent
   grounds itself in the decision records by itself.
3. Tell the user, in one line, to **switch into the subagent via the Agent Hub
   (`Alt+A`)** and answer its questions there. The grill happens inside that
   subagent, round by round — not in this session.
4. Do nothing else. Do not design, plan, summarize, or answer the grill's
   questions yourself. Your turn is over once the agent is dispatched.
