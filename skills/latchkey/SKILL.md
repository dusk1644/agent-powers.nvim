---
name: latchkey
description: Unattended multi-step relay and on-duty dialog supervision (/latchkey). Neovim pre-warms and arms a background Watcher via agent-buffer to supervise permission/choice dialogs per policy (auto, allow_all, conservative), verify each step, drive the next step, and maintain the handoff log while the foreground Doer executes cleanly.
---

# Latchkey Relay & On-Duty Supervision (`/latchkey`)

You are the foreground **Doer** (primary builder). Your human is stepping away and wants a long multi-step task completed cleanly without stalling on interactive dialogs or going off the rails.

Neovim has already pre-warmed and armed a background **Watcher** (`$AVIM_LATCHKEY_WATCHER`, policy `$AVIM_LATCHKEY_POLICY`, budget `$AVIM_LATCHKEY_MAX_STEPS` steps) supervising your terminal. The Watcher handles allowed permission/choice dialogs, verifies each completed step, nudges you to the next step, and maintains the handoff log (`$AVIM_LATCHKEY_LOG`).

**Do NOT spawn another Watcher or edit `$AVIM_LATCHKEY_LOG` yourself** — focus strictly on executing the work inside `cwd`.

## 1. Turn-1 Charter Check

- **If the user gave a clear task or explicit step list**: state your concise numbered checklist (with each step's verification command) and start **Step 1 immediately** in the same turn.
- **If the goal is genuinely ambiguous**: propose a short numbered checklist with verification commands and ask for one-round confirmation before editing files.
- Inline `[auto]` / `[allow_all]` / `[conservative]` overrides `$AVIM_LATCHKEY_POLICY` (defaults to `auto`).

## 2. Step Execution Discipline

- Work strictly inside `cwd`, one bounded step at a time.
- Run each step's verification command yourself (build / test / lint / typecheck) before reporting completion.
- At the end of Step `N`, print a concise summary of changed files and exact verification results, ending with a single final line:
  ```
  LATCHKEY_STEP_<N>
  ```
  Then pause briefly for the Watcher's verification or next-step instruction.
- If the Watcher sends `[from <watcher>] ...` reporting a verification failure, fix the root cause cleanly before re-emitting `LATCHKEY_STEP_<N>`.
- After the final step passes, summarize the outcome and end your final line with:
  ```
  LATCHKEY_ALL_DONE
  ```
- Never spawn nested sub-agents during a Latchkey run.
