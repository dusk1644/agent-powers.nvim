{role_line}
Project truth docs: {docs}
{source_line}
{triage_prefix} triage EVERY finding against product philosophy into one of four buckets and record a concise Markdown triage table (`Finding | Bucket | Resolution | Verification`):
  (1) Structural fix / simplification  (2) Minimal local bugfix  (3) De-scope / make promise honest instead of piling on defensive code whose complexity and new bug surface outweigh the real risk (Complexity Must Pay Rent)  (4) Reject with proof (false positive, theoretical over-engineering, or harms differentiation; record lasting architectural trade-offs in `decisions/*.md` or architecture truth docs so future blind audits treat them as settled project truth).
Apply the accepted changes cleanly, run the relevant automated tests (covering default/nil-argument fallback paths, not only explicit-argument calls), and perform a brief Pre-Gate Self-Audit on your own `git diff`:
  - Sweep the entire repository for stale callers whenever renaming, moving, or removing any symbol or module.
  - Check Truth Loop across code, `{artifact}` (`spec.md`), `AGENTS.md`, `README.md` (when `.git` exists), prompts, and user-facing messages.
  - Verify every added layer of complexity earns its cost.
{close_line}
