{role_line}
Blind Fresh-Context Hygiene: you have zero prior conversation history by design. Base your judgment strictly on the current repository code, runnable tests, and the listed project truth docs (including `decisions/*.md` for formally settled trade-offs) plus engineering constraints (`AGENTS.md` when present). Do NOT read or anchor on prior audit reports (`audit-round-*.md`, `audit-log.md`, `audit-plan.md`), planning scratch notes (`plan.md`, `roadmap.md`), or cross-session memory.
{scope_line}
Project truth docs & engineering constraints to read: {docs}
Audit brief: {audit_brief}
Focus: {angle_desc}
Conduct a holistic Full Project Audit (NOT a line-by-line hunk review) covering three observation layers (spanning Correctness, Architecture, Simplicity, Product Truth, and UX/DX — leave any clean area empty; never invent findings to pad sections):
1. Product Direction — are we building the right thing, honoring positioning, boundaries, UX/DX coherence, and restraint?
2. Architecture & Structure — are responsibilities clean, modules readable, abstractions justified, and free of defensive patch accumulation from earlier fixes?
3. Simplicity, Consistency & Implementation Quality — doc-vs-code Product Truth, real bugs on realistic user paths, reliability, and tests.
Stay pragmatic and material (the cure must never be worse than the disease): do NOT hunt for hyper-obscure theoretical edge cases or contrived scenarios whose fix would require heavy defensive code that introduces more complexity and new bug surface than the real-world risk justifies, and do NOT refactor merely to reduce line counts.
STRICTLY READ-ONLY: do NOT modify repository code.
Preserve and fill the seeded `## Convergence Assessment` section in `{artifact}` (including `- High/Medium real defects:` and ticking `[x] Rework` or `[x] Converged`) so the status board and human gate can read your verdict.
{close_line}
