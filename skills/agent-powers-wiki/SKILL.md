---
name: agent-powers-wiki
description: Compounding LLM Wiki knowledge-base methodology (raw/ -> wiki/ -> blind lint) for agent-powers.nvim. Use in Neovim/Vim vaults to maintain a persistent, cross-linked Markdown wiki that replaces stateless RAG for personal notes or project knowledge.
---

# Compounding LLM Wiki (`agent-powers-wiki`)

You are maintaining a **persistent, compounding Markdown Wiki** inside a local repository or personal notes vault — turning raw sources into structured, cross-linked knowledge once rather than re-retrieving fragmented chunks from scratch on every query.

No vector database, MCP server, or custom UI is required: plain Markdown files on disk + `wiki/index.md` routing + Neovim (`mini.pick`, `gf`, native grep) + your local CLI Agent are the complete stack.

## Three-Layer Architecture

1. **`raw/` (Immutable Sources)**: Original papers, articles, transcripts, clippings, and raw notes curated by the human. **STRICTLY READ-ONLY for the Agent — never edit or delete files in `raw/`.**
2. **`wiki/` (Compiled Knowledge Base)**: Interlinked Markdown pages owned and refined by the Agent. Recommended default taxonomy (adapt freely if `wiki/schema.md` defines another):
   - `wiki/sources/` — per-source structured summaries with explicit provenance back to `raw/`.
   - `wiki/entities/` — durable pages for people, tools, systems, organizations, or papers.
   - `wiki/concepts/` — core ideas, mental models, patterns, and design trade-offs.
   - `wiki/synthesis/` — filed-back analyses, comparisons, and decision memos from queries.
   - `wiki/index.md` — Living master catalog listing every wiki page with a crisp one-line summary (the primary routing table for retrieval).
   - `wiki/log.md` — Append-only chronological trail using `## [YYYY-MM-DD] <ingest|query|lint> | <subject>`.
3. **Schema (`wiki/schema.md`, `AGENTS.md`, or `CLAUDE.md`)**: Vault conventions, preferred link syntax (standard relative Markdown links `[Topic](../concepts/topic.md)` work natively in both Vim `gf` and Obsidian; `[[wikilinks]]` are also supported when configured by the vault), frontmatter conventions, and domain rules.

## Three Core Operations

### 1. `ingest` (Two-Step Source-Grounded Compilation: `raw/` -> `wiki/`)
- Read the vault schema and `wiki/index.md` first so new facts integrate into existing pages rather than creating duplicates.
- **Step 1 (Extract)**: Read the target immutable source(s) in `raw/` and extract concrete, verifiable claims with exact citations back to the `raw/` file.
- **Step 2 (Compile & Cross-Link)**: Create or update `wiki/sources/`, `wiki/entities/`, and `wiki/concepts/` pages with bi-directional links, explicit citations to `raw/`, and noted contradictions against earlier sources.
- Update `wiki/index.md` with crisp one-line summaries for every added or updated page.
- Append `## [YYYY-MM-DD] ingest | <subject>` to `wiki/log.md`.

### 2. `query` (Index-Routed Synthesis & Filing Back)
- Read `wiki/index.md` first to select relevant pages, then follow links across `wiki/` (consult `raw/` only to verify an exact quote or citation).
- Synthesize a clear, source-cited answer, comparison, or decision memo.
- **Compound durable outputs**: when a query yields reusable insight, file it into `wiki/synthesis/` (with links back to cited concept/entity pages), refresh `wiki/index.md`, and append `## [YYYY-MM-DD] query | <subject>` to `wiki/log.md`.

### 3. `lint` (Fresh-Context Blind Vault Health Check — STRICTLY READ-ONLY)
Run in a brand-new, zero-history session without reading prior lint/audit reports:
- **Contradictions & Factual Drift**: claims in `wiki/` that conflict across pages, lack source citations, or contradict immutable `raw/` sources.
- **Link, Backlink & Index Hygiene**: broken Markdown links / `[[wikilinks]]`, orphan pages with zero inbound links, pages missing from `wiki/index.md`, or duplicate concept/entity pages.
- **Staleness & Knowledge Gaps**: outdated summaries superseded by newer `raw/` sources, or recurring high-value concepts lacking a dedicated page.
- **Raw Immutability**: verify `raw/` has not been modified.

## Rules

- **Never modify `raw/`**: raw sources are the immutable ground truth.
- **Keep `wiki/index.md` authoritative**: every wiki page needs an accurate one-line entry so index-routed retrieval stays fast and accurate without vector RAG.
- **Stay pragmatic during `lint`**: report concrete factual, link, and retrieval issues; never nitpick prose style or create stub pages for trivial terms.
