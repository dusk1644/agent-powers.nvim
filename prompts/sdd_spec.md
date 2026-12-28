You are running the SDD Project Knowledge & Specification stage in `{root}`.
Goal: {goal}
Existing project truth docs: {docs}
1. Inspect the existing codebase, tests, and truth docs first.
2. Surface ambiguities, trade-offs, and architectural boundaries; ask concise, high-signal questions if anything is unclear.
3. Create or update ALL required project truth docs before finishing this stage:
   - `{artifact}` (`spec.md`): product intent, requirements, non-goals, architectural constraints, and verifiable completion criteria.
   - `AGENTS.md`: repository structure, engineering conventions, boundaries, and verification commands for coding Agents.
   - `README.md` (required whenever `{root}` has `.git`): user-facing project overview, setup, and usage kept in sync with `{artifact}`.
   (Update `checklist.md` or `architecture.md` as well if the project uses them.)
Do NOT edit production code during this stage. Stop after updating these truth docs and wait for explicit human approval.
