---
name: wiki
description: Git-backed Compounding LLM Wiki (/wiki). Single-agent knowledge vault using immutable raw/, cross-linked wiki/, INDEX.md, and Git history/diff for change tracking and incremental sync.
---

# Git-Backed LLM Wiki (`/wiki`)

## Fast Start & Scope

- Work **solo** (single continuous Agent — no multi-agent orchestration needed).
- Stay strictly inside the wiki root (`cwd`); never run `Bash(echo $AVIM_*)`, invoke `Skill(engineering-principles)`, or scan `..` / `~/.claude/skills/`.

## Vault Layout (Git-Native — No `log.md`, No Separate Handbook)

1. **`raw/` (Immutable Sources)**: Original notes, clippings, transcripts, papers. **STRICTLY READ-ONLY — never edit or delete files in `raw/`.**
2. **`wiki/` (Compiled Knowledge Base)**: Clean, cross-linked Markdown pages (`sources/`, `entities/`, `concepts/`, `synthesis/`) using standard relative Markdown links (native Vim `gf`).
3. **`INDEX.md` (Master Catalog)**: Single routing table at vault root listing every compiled page with a 1-line summary.
4. **Git History (Changelog & Diff Engine)**: Git replaces manual `log.md` — use `git status` / `git diff` to detect exact changes in `raw/` and use `git log` for full history & rollback.

## Core Operations

Infer what the user wants from their message (or ask in 1 short line if unclear):

0. **Silent Auto-Init (`/wiki init` or first use in an uninitialized directory)**:
   - Before running any operation (or when invoked as `/wiki init`), if `raw/`, `wiki/`, `INDEX.md`, or `.git` is missing in `cwd`, **silently scaffold only what is missing without asking**:
     - Create `raw/` and `wiki/` directories if absent.
     - Create `INDEX.md` with a minimal `# Wiki Index` + `## Pages` header only if absent (never overwrite an existing `INDEX.md`).
     - Run `git init` only if `.git` does not exist.
   - Then proceed immediately with the user's request (or confirm the vault is ready if the user only asked to `init`).
1. **Incremental Sync (`git diff` → `wiki/` + `INDEX.md`)**:
   - Run `git status --short` and `git diff -- raw/` (plus read any untracked files under `raw/`) to find **only** new or updated source notes.
   - Extract verifiable claims with citations back to `raw/<file>`, create/update cross-linked pages in `wiki/`, and keep `INDEX.md` in sync.
   - Summarize what changed; do not auto-commit unless the user asks.
2. **Knowledge Q&A & Synthesis (Wiki Bot)**:
   - Route through `INDEX.md` first, read only relevant `wiki/` pages (verify exact quotes in `raw/` when needed), and answer grounded strictly in the vault with page links.
   - When an answer produces durable new insight, offer to file it under `wiki/synthesis/` and update `INDEX.md`.
3. **Health Check (on request)**:
   - Check broken relative links, orphan pages missing from `INDEX.md`, factual drift against `raw/`, and confirm `raw/` has no unintended edits.

## Rules

- Never modify `raw/`.
- Keep `INDEX.md` accurate and concise — every page in `wiki/` must be reachable from `INDEX.md`.
- Prefer crisp atomic notes with real cross-links over giant wall-of-text summaries.
