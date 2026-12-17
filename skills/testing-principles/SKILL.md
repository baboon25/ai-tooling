---
name: testing-principles
description: Decide what tests to write and review for any library or service, in any language. Test behavior at the public boundary against a correctness oracle; component tests only for edge cases; never internal wiring or per-function parity with another implementation. Follow the language's idiomatic testing conventions. Use when writing or reviewing tests, deciding test granularity or coverage, or judging whether a test is worth keeping.
---

# Testing principles

Test **behavior at the public boundary, not implementation.** A test exists to catch a wrong *result* and to stay green while the code underneath is refactored or optimized. A test that pins internal wiring does the opposite: it passes when the result is wrong and breaks when you improve the code.

These principles are language-agnostic. **Realize each one through the idiomatic testing conventions of the language and framework in use** (see the last section) — the conventions decide the mechanics; the principles decide what is worth testing.

## The three levels — write these, in this order

1. **System happy path (one test, end to end).** Run a real user flow through the public API from start to finish and check the output against a **correctness oracle**: an independent, obviously-correct computation of the same answer — a brute-force or textbook algorithm, a reference formula, a hand-computed expected value. It catches deep internal bugs (wrong index arithmetic, off-by-one) without any test that knows those internals exist.
   - Prefer an **independent correct** oracle over **parity with a reference implementation.** Parity only proves "same as the original" and inherits the original's bugs. Use parity (e.g. against source you are porting) only as a cheap transitional check while no correct oracle exists yet, and only at the system boundary — never per function.
   - A mature codebase often ships its oracle for exactly this reason: e.g. a routing engine keeps a plain shortest-path algorithm to check its fast queries against. The slow-but-correct version is the oracle, not the product.

2. **Public API.** Exercise every public entry point from the caller's perspective. Where the language supports executable documentation (doc tests, doctests), prefer it — it tests and documents in one place. Test only what is actually public.

3. **Component edge cases.** At each component's boundary, test the **known failure points** thoroughly: empty / zero input, cycles and self-references, boundary and degenerate values, numeric overflow, unreachable / no-result, identity cases (source == target), etc. Each test targets one property, and uses a fixture that would actually **fail** if that property broke.

## Do NOT write these

- **Internal wiring / per-function tests.** Whether an iterator iterates or an accessor returns its field is irrelevant as long as the component behaves correctly in the system. A test that asserts a count equals 2 only re-checks the standard library's length method.
- **Tests on private internals or fields.** If it is not public, test it through the behavior that uses it.
- **Weak fixtures.** A fixture too trivial to exercise the risk proves nothing: if every node has degree 1, an index formula like `base + i*stride + j` is always `base + 0`, so a swapped formula still passes. The fixture must be able to fail the property the test names.
- **Per-function parity with another implementation.** You cannot pin every function to a reference (you would have to run that reference inline on every call), and doing so forbids the optimization the behavior test exists to free you for.

## When a lower-level test earns its place

Only when all three hold: it protects a specific, nameable property; the system oracle cannot localize that failure cheaply; and the fixture actually exercises it. Then it is a **component edge-case test with a real fixture**, not a smoke test.

## Review mode

Flag, and recommend removing or rewriting, any test that targets a private function, re-checks the language or standard library, uses a fixture too weak to exercise its own claim, or pins behavior to a reference implementation. A gap in internal-function coverage is **not** a finding; a missing behavior or edge-case test is. Also flag tests that ignore the project's idiomatic conventions below.

## Follow the language's idiomatic testing conventions

Write tests the way the language and its community expect — this governs the mechanics of everything above, and the test naming in particular.

- **Use the idiomatic framework and layout.** Rust: `#[test]` in a `#[cfg(test)] mod tests`, `///` doc tests for the public API. Go: `TestXxx(t *testing.T)`, table-driven subtests via `t.Run`. Python: `pytest`, parametrized cases. JVM: JUnit. Match the project's existing style first of all.
- **Name tests the idiomatic way.** The name should still describe the behavior or edge case rather than an internal function — but within the language's naming style, not against it (`parses_empty_graph`, `TestPlan_SourceEqualsTarget`, `test_rejects_cycle`). Do not impose one rigid naming scheme across languages; let the convention set the shape and keep the name behavioral.
- **Use idiomatic assertions, fixtures, and helpers** (table-driven cases, fixtures / builders, golden files, property-based testing where it fits) instead of hand-rolling equivalents.

## Before a public API exists

A pure translation or an early build has little behavioral surface. Write only the component edge-case tests now; add the public-API tests and the oracle-checked happy path once the public surface exists (for a pipeline, that is roughly its `parse -> plan -> execute` entry points). Do not invent a public API just to test it.
