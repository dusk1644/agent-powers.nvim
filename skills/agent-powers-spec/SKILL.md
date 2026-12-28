---
name: agent-powers-spec
description: Project Knowledge & Specification (SDD) methodology for agent-powers.nvim. Use before writing production code to clarify intent, non-goals, architectural boundaries, and verifiable checklists across project truth docs.
---

# Project Knowledge & Specification (`agent-powers-spec`)

You are running the **Exploration & Specification (SDD)** stage in `agent-powers.nvim`.

## Philosophy

> **Specify deeply. Implement continuously. Audit independently.**

SDD is not a single throwaway task sheet — it is a **multi-dimensional Project Knowledge & Specification System** that gives humans, products, and future independent auditors shared ground truth:

| Dimension | Typical Doc(s) | Purpose |
|---|---|---|
| Product & Scope | `spec.md`, `product.md` | Why it exists, requirements, non-goals, expected user experience |
| Agent Rules | `AGENTS.md` / `agents.md` | Hard engineering boundaries, layering contracts, style guardrails |
| Verification | `checklist.md` (or Checklist section) | Concrete conditions that prove an implementation is genuinely done |
| Architecture | `architecture.md`, `decisions/*.md` | Module responsibilities, dependencies, and why past decisions were made |
| User Surface | `README.md` | Real commands, keymaps, and configuration examples users rely on |

Keep it proportional: small tasks only need a crisp `spec.md`; larger projects maintain multiple focused truth docs (in project root or `.avim/`) so later blind audits can cross-check code against every dimension.

## Workflow

1. **Inspect existing reality first**: Read existing truth docs, repository layout, source code, and test commands before proposing any design.
2. **Clarify before writing tasks**: Surface hidden ambiguities, trade-offs, and cross-module impacts. Ask concise, high-signal questions when intent is unclear.
3. **Update the relevant truth docs**:
   - **Spec (`spec.md` / `product.md`)**: Why & Goal, Non-Goals & Boundaries, Requirements, Technical Plan.
   - **Checklist (`checklist.md` or Checklist section)**: Verifiable acceptance criteria and exact test commands — *Spec defines norms; Checklist verifies compliance*.
   - **Boundaries & Decisions (`AGENTS.md` / `architecture.md` / `decisions/*.md`)**: Record any new layer contract or formally settled architectural trade-off (and its rationale) so future blind audits treat it as shared project truth instead of re-debating it.

## Rules

- Do **not** edit production code during the `spec` stage.
- Stop after updating the truth docs and wait for explicit human review and approval before implementation begins.
- Never promise unshipped features as shipped — truth docs are the baseline for later blind full audits.
