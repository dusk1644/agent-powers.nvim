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
- **Code Volume Is Not Progress**: Removing duplication or shrinking an unnecessary layer beats adding lines.
- **Truth Loop**: Whenever renaming, moving, or removing any symbol or module, sweep the entire repository for stale callers and keep code, docs, prompts, and tests aligned.

## 3. Audit Principles

- **Focus on Real Bugs & Realistic User Paths**: Prioritize concrete defects, broken invariants, and real UX/DX failures over contrived scenarios.
- **Inspect Architecture & Long-Term Cost**: Evaluate boundaries, coupling, defensive patch bloat, and maintainability.
- **Verify Spec, Docs & Code Together**: Contradictions between promised behavior and real code are concrete defects.
- **Evidence Over Opinion**: Every finding must cite `file:line`, observed behavior, or executed test output — never speculation.
- **Distinguish Defects, Trade-Offs & Taste**: Respect formally settled trade-offs (`decisions/*.md` or architecture docs) unless concrete new evidence invalidates them; never pad reports with personal style taste.
- **Never Make the Cure Worse Than the Disease**: Do not hunt for hyper-obscure theoretical edge cases or recommend heavy defensive machinery whose complexity and new bug surface outweigh the real-world risk.

## 4. Workflow & Collaboration Principles

- **Spec Is Formal Truth**: Code implements approved truth docs; unplanned scope changes update truth docs first.
- **Diverge in Discussion, Converge in Spec**: Exploration may explore options and objections freely, but final truth docs (`spec.md`, `AGENTS.md`, `README.md`) must be crisp and reconciled.
- **Human Owns Major Trade-Offs**: Surface disagreements and rejected alternatives (and why they were rejected) clearly for human decision.
- **Independent Context for Challenges & Audits**: Challengers and auditors run in isolated fresh sessions without inheriting Main's reasoning transcript or anchoring on prior audit reports.
- **Single-Main Write & Dispatch Authority**: Only `main` writes formal specs/code and (in `preset` mode) dispatches read-only helpers; helpers never spawn sub-agents.
- **Evidence-Backed Completion**: Never declare work done without real artifacts, diffs, or executed test results.
