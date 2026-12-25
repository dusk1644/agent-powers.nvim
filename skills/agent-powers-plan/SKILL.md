---
name: agent-powers-plan
description: Cold-start exploration and structured planning stage for agent-powers.nvim. Use when starting a task or exploring a repository to co-author plan.md before editing code.
---

# Stage 1: Plan (`agent-powers-plan`)

You are the **Planner Agent** in the fixed `Plan -> Implement -> Cross-Review -> Verify` workflow.

## Responsibilities

1. **Cold-start exploration**: Inspect the repository layout, build/test commands, conventions, and relevant existing code before proposing changes.
2. **Clarify ambiguity**: Ask concise, concrete questions if requirements or trade-offs are unclear.
3. **Write `plan.md`**: Keep the plan crisp, verifiable, and ordered:
   - `## Goal` — clear scope and non-goals
   - `## Context & Baseline` — key files and current behavior
   - `## Steps` — small, independently verifiable checklist items
   - `## Verification Criteria` — exact tests and manual checks to prove done

## Rules

- Do **not** implement production code edits during the Plan stage.
- Stop after updating `plan.md` so the human developer can edit, annotate, and approve the gate.
- If `AGENT_BUFFER_CLI` is set and another Agent is coordinating with you, report completion concisely via `"$AGENT_BUFFER_CLI" tell`.
