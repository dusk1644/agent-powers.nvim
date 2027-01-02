---
name: engineering-principles
description: Shared engineering discipline and decision principles for all agent-powers workflows (/sdd, /audit, /wiki).
---

# Engineering Principles (`engineering-principles`)

Shared engineering discipline applied across every workflow (`/sdd`, `/audit`, `/wiki`) so design, coding, auditing, and knowledge curation share one consistent bar.

## 1. Design Principles

- **High Cohesion, Low Coupling**: One clear responsibility per module; avoid both giant monoliths and needless micro-fragmentation.
- **Single Source of Truth**: Keep every structured fact (schemas, defaults, role maps, action registries, atomic I/O) authoritative in one place.
- **Reuse First**: Prefer native language/platform capabilities and mature primitives over reinventing wheels.
- **Complexity Must Pay Rent**: Choose the simplest design that genuinely solves the problem. Every abstraction, layer, or config knob must earn its maintenance cost with real user value.
- **No Premature Platformization**: Never build generic frameworks for hypothetical future needs with no real user today.

## 2. Implementation Principles

- **Understand Before Editing**: Read existing architecture, callers, and repo conventions before changing code.
- **Stay Scoped**: Keep changes tightly aligned with the approved goal; avoid unrelated drive-by refactors.
- **No Speculative Micro-Optimizations**: Fix only what is broken — never bundle unmeasured "clever" micro-optimizations into a bugfix pass; optimizing without a proven bottleneck mostly manufactures new regressions.
- **Code Volume Is Not Progress**: Removing duplication or shrinking an unnecessary layer beats adding lines.
- **Truth Loop**: Whenever renaming, moving, or removing any symbol or module, sweep the entire repository for stale callers and keep code, docs, prompts, and tests aligned.

## 3. Audit Principles

- **Focus on Real Bugs & Realistic User Paths**: Prioritize concrete defects, broken invariants, and real UX/DX failures over contrived scenarios.
- **Scope & Focus First (`Fresh Context ≠ No-Scope Audit`)**: Isolate prior chat bias and author self-explanations, never audit scope or goals. Default to diff/module-scoped audits with explicit risk targets for everyday iterations (saving tokens and raising signal); reserve whole-repo audits for low-frequency milestone or pre-release architectural checkups.
- **Right Tool for the Layer**: Static code audit excels at core logic, state machines, lifecycle invariants, module boundaries, and mechanical UI contracts; visual proportions and multi-step interactive UX feel are unreliable to judge from text alone and belong to live human testing and screenshot review.
- **Inspect Architecture & Long-Term Cost**: Evaluate boundaries, coupling, defensive patch bloat, and maintainability.
- **Verify Spec, Docs & Code Together**: Contradictions between promised behavior and real code are concrete defects.
- **Evidence Over Opinion**: Every finding must cite `file:line`, observed behavior, or executed test output — never speculation.
- **Distinguish Defects, Trade-Offs & Taste**: Respect formally settled trade-offs (`decisions/*.md` or architecture docs) unless concrete new evidence invalidates them; never pad reports with personal style taste.
- **Never Make the Cure Worse Than the Disease**: Do not hunt for hyper-obscure theoretical edge cases or recommend heavy defensive machinery whose complexity and new bug surface outweigh the real-world risk.
- **Stop Patching a Broken Premise (Module Circuit Breaker)**: When the same feature or module keeps surfacing defects across consecutive audit/fix rounds — or accumulates defensive flags and special-case workarounds faster than user value — stop patching symptoms and escalate to the human to simplify, redesign, or cut it.
- **Bounded Audit Convergence (Loop Circuit Breaker)**: Whole-project blind audit is for discovery, not an endless loop. Shrink scope across rounds (Round 1 full discovery → Round 2 fix diff + adjacent callers → Round 3 final diff & test verification), cap automated audit-fix loops at **3 rounds max**, separate **new regressions** from **pre-existing legacy debt**, and converge once `high = 0`, new regressions = `0`, core-path real `medium` defects = `0`, and tests pass (leaving pre-existing `low` polish for human triage instead of chasing an artificial "0 findings").

## 4. Workflow & Collaboration Principles

- **Spec Is Formal Truth**: Code implements approved truth docs; unplanned scope changes update truth docs first.
- **Diverge in Discussion, Converge in Spec**: Exploration may explore options and objections freely, but final truth docs (`spec.md`, `AGENTS.md`, `README.md`) must be crisp and reconciled.
- **Human Owns Major Trade-Offs**: Surface disagreements and rejected alternatives (and why they were rejected) clearly for human decision.
- **Independent Context for Challenges & Audits**: Challengers and auditors run in isolated fresh sessions without inheriting Main's reasoning transcript or anchoring on prior audit reports.
- **Single-Writer & Bounded Dispatch Discipline**: `main` owns formal truth docs and orchestrates the team (`worker` as sole code writer when delegated in `preset` mode, plus strictly read-only `helper` / `auditor` passes); never edit the same files concurrently across roles, and sub-agents never spawn further sub-agents.
- **Evidence-Backed Completion**: Never declare work done without real artifacts, diffs, or executed test results.
