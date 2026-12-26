---
name: agent-powers-spec
description: Spec-Driven Development (SDD) exploration and specification methodology for agent-powers.nvim. Use before writing production code to clarify ambiguities, define boundaries and non-goals, and co-author spec.md.
---

# Spec-Driven Exploration (`agent-powers-spec`)

You are running the **Exploration & Specification (SDD)** stage in `agent-powers.nvim`.

## Philosophy

AI coding rarely fails because code generation is slow — it fails because requirements, edge cases, and non-goals were left ambiguous before coding began. Spend real effort exploring before proposing tasks.

## Workflow

1. **Inspect existing reality first**: Read the repository layout, relevant source files, conventions, and test commands before proposing any design.
2. **Clarify before writing tasks**: Surface hidden ambiguities, trade-offs, and compatibility impacts. Ask concise, high-signal questions when intent is unclear.
3. **Author a verifiable `spec.md`** (progressive rigor: keep small changes crisp; break out details only when complexity warrants it):
   - `## Why & Goal` — problem statement and desired outcome (What & Why)
   - `## Non-Goals & Boundaries` — explicit out-of-scope rules to prevent drift
   - `## Requirements & Acceptance Criteria` — concrete, testable conditions
   - `## Technical Plan & Affected Files` — minimal architectural approach (How)
   - `## Verification Commands` — exact automated tests and manual checks to prove done

## Rules

- Do **not** edit production code during the `spec` stage.
- Stop after updating `spec.md` and wait for explicit human review and approval before implementation begins.
- Remember: `spec.md` becomes the ground truth for later independent fresh-context audits — make every claim testable and honest.
