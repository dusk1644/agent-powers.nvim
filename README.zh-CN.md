# agent-powers.nvim

**面向 Neovim 0.13+ 的原生 CLI Skill 工作流工具包——开箱内置 SDD、Fresh-Context Audit、Latchkey 留守接力与 Git 驱动的 LLM Wiki。**

严格构建于 [agent-buffer.nvim](https://github.com/dusk1644/agent-buffer.nvim) 公开 API 之上。

> **Specify deeply. Implement continuously. Audit independently.**（充分定义，持续实现，独立审计。）

[English](./README.md)

---

**`agent-powers.nvim`** 将经过真实工程闭环打磨的方法论沉淀为短名 CLI Agent **Skills**（`sdd`、`audit`、`latchkey`、`wiki`、`workflow`、`engineering-principles`），并搭配轻量 Neovim 启动器、声明式用户自定义工作流（`workflow.json` + `SKILL.md`）、3 窗格悬浮角色编排器以及基于 `agent-buffer.nvim` 的物理零上下文隔离。

- **宿主只负责优雅启动，Skill 定义工程方法论，CLI Agent 执行工作。**
- **默认人工把关**：`:AgentPowersLaunch` 始终以 `submit = false` 预填最短原生 Skill 命令（`/sdd [preset] `、`$audit [simple] `、`/latchkey [auto] `、`/wiki `），等你补充或确认后再按回车；Skill 在真相文档、审计结论与放行红线处主动停下交由人审阅。

## 内置原生 Skill 工作流

| 工作流 | 触发命令 | 模式 / 策略 | 上下文与隔离模型 | 适用场景 |
|---|---|---|---|---|
| **`sdd`** *(默认)* | `/sdd [preset\|simple]`（Codex 为 `$sdd`） | `preset`（经 `$AGENT_BUFFER_CLI` 四角色协同） / `simple`（单 Agent） | 持续 `main` 会话 + 按需派生 `worker`/`helper`/`auditor` | 端到端功能研发与架构演进 |
| **`audit`** | `/audit [preset\|simple]`（Codex 为 `$audit`） | `preset`（Auditor + Helper 交叉复核） / `simple`（单 Agent） | 强制 `fresh = true` 隔离会话、多 CLI 自动异构选型、仓库外隔离报告路径（`AVIM_AUDIT_PATH`） | 全项目盲审与结构治理 |
| **`latchkey`** | `/latchkey [auto\|allow_all\|conservative]`（Codex 为 `$latchkey`） | 放行策略：`auto` *（默认）* / `allow_all` / `conservative` | 后台预热 `watcher`（首轮回车武装，等待期 0 token）盯防前台 `doer`（默认 `helper` + `main`），单次 fail-closed 弹窗代批 + 单步验收 + 阅后即焚交接日志 | 无人值守多步接力与离席弹窗值班 |
| **`wiki`** | `/wiki`（Codex 为 `$wiki`） | 单 Agent 持续会话 | 只读 `raw/` → 交叉链接 `wiki/` + `INDEX.md`（首次自动静默初始化），直接用 Git 历史与 `git diff` 追踪演化 | Vim-as-Obsidian 个人知识库 / 替代无状态 RAG 的项目知识库 |

## 安装（lazy.nvim）

```lua
{
  "dusk1644/agent-powers.nvim",
  dependencies = { "dusk1644/agent-buffer.nvim" },
  opts = {
    default_workflow = "sdd",    -- "sdd" | "audit" | "latchkey" | "wiki"
    mode = "preset",             -- "preset"（多角色协同）| "simple"（单 Agent）
    profile = "collaborative",   -- "solo" | "collaborative" | "audit_focused"
    audit_storage = "state",     -- "state"（默认隔离在仓库外 state 目录）或 "project"
    latchkey = {
      doer = nil,       -- 干活 Agent profile（nil 默认回退 roles.main）
      watcher = nil,    -- 值班 Agent profile（nil 默认回退 roles.helper）
      policy = "auto",  -- "auto" | "allow_all" | "conservative"
      max_steps = 10,
    },
    roles = {
      main = nil,    -- 主控规划与编排（默认取 agent-buffer 的 default_profile）
      worker = nil,  -- 执行者 / 主力编码
      helper = nil,  -- 只读协助者（查代码与外部资料）
      auditor = nil, -- 独立盲审审计员（多 CLI 自动异构）
    },
    role_notes = {
      worker = "Execute & code",
      helper = "Search & assist",
      auditor = "Review & guard",
    },
    user_workflows_dir = nil,    -- 可选用户工作流目录（<name>/workflow.json + SKILL.md，默认 stdpath("config")/agent-powers/workflows）
    extra_skill_dirs = {},       -- 可选额外 Skill 父目录（<name>/SKILL.md），随内置 Skills 一同软链
  },
}
```

## 一句话长出新工作流（`/workflow`）

市面上不少多 Agent 框架逼着你手写冗长脆弱的 YAML 状态机或 DAG 编排脚本。**`agent-powers.nvim` 把宿主做到极薄，直接通过 `/workflow` 让 CLI Agent 用自然语言为你生成新工作流：**

- **口述套路，直接变成一等工作流**：对 `/workflow` 描述你的团队流程（比如发版门禁、数据库迁移检查、PR 分诊），Agent 在 `user_workflows_dir` 下生成极简两件套（`<name>/workflow.json` + `<name>/SKILL.md`）。
- **Markdown 承载方法论，7 键 JSON 只管宿主路由**：无需学任何 DSL——`workflow.json` 严格只校验 7 个白名单字段（角色、是否零上下文隔离、是否支持单/多 Agent 模式及宿主布局 `agent` / `docs` / `tree`），自动拦截未知键与保留名冲突（`sdd`、`audit`、`latchkey`、`wiki`、`workflow`、`engineering-principles`、`buffer` 及 `extra_skill_dirs` 中已有 Skill）。
- **写完即全平台可用**：新工作流自动软链到本机全部已检测的 CLI Agent，并立刻出现在 `:AgentPowersLaunch`、`:AgentPowersPresets` 以及 aVim 等宿主界面中。

| 字段 | 类型 | 默认值 | 说明 |
|---|---|---|---|
| `label` *（必填）* | `string` | — | 短展示名 |
| `description` | `string` | `"User workflow (<layout>)"` | 可选一句话简介 |
| `role` | `string` | `"main"` | `"main"` \| `"worker"` \| `"helper"` \| `"auditor"` \| `"wiki"` |
| `fresh` | `boolean` | `false` | 是否强制零上下文隔离启动（`fresh = true`） |
| `supports_mode` | `boolean` | `false` | 是否支持 `preset` / `simple` 双模式 |
| `layout` | `string` | `"agent"` | 宿主布局提示：`"agent"` \| `"docs"` \| `"tree"` |
| `docs` | `string[]` | `nil` | `layout == "docs"` 时的项目内相对文件路径数组 |

Lua 辅助入口：`require("agent-powers").wiki_init({ root = ... })` 用于初始化 Wiki 知识库脚手架（`raw/`、`wiki/`、`INDEX.md` 及 `git init`）。

## 命令一览

| 命令 | 说明 |
|---|---|
| `:AgentPowersPresets` | 打开 3 窗格悬浮角色预设面板（支持 `SDD`、`Audit`、`Latchkey`、`Wiki`：`1 Workflow`、`2 Mode/Policy`、`3 Roles` 与 Skill 软链） |
| `:AgentPowersLaunch <wf> [mode\|policy] [args]` | 预填当前 CLI 原生 Skill 命令（`/sdd [preset] `、`/audit [simple] `、`/latchkey [auto] `、`/wiki `，不自动发送），等待输入具体需求 |
| `:AgentPowersLinkSkills[!] [scope]` | 以 Junction/软链共享安装内置 Skills（`sdd`、`audit`、`latchkey`、`wiki`、`workflow`、`engineering-principles`、`buffer` 及用户自定义工作流，默认 `detected` 自动扫描本机 CLI；支持 `all`/`agents`/`claude`/`gemini`/`project`，`!` 先备份再替换冲突） |
| `:AgentPowersSyncSkills[!] [scope]` | 复制同步内置 Skills（默认 `detected`，支持 `all`/`agents`/`claude`/`gemini`/`project`；`!` 先备份再覆盖修改冲突） |
| `:checkhealth agent-powers` | 检查 Runtime、角色映射、异构审计配对、续聊参数自检、Skills 状态与审计隔离目录 |

---

## 核心工程原则

1. **物理级零上下文盲审（`Fresh Context ≠ Blind Context`）** — 每次 `/audit` 强制以 `fresh = true` 派生隔离会话（经 `ab.resume_flags` 统一剥离续聊参数），多 CLI 环境自动优先异构模型，并默认将审计报告路径（`AVIM_AUDIT_PATH`）隔离在仓库外 `stdpath("state")/agent-powers/audits/<hash>/`，避免历史报告污染后续盲审。
2. **有策略护栏的离席值班监督（`Latchkey`）** — 无脑开 `--dangerously-skip-permissions` 等于放弃一切安全底线；Latchkey 改为用独立后台 **Watcher** 实时看护前台 **Doer**：
   - **后台预热 + 回车武装**：打开 Latchkey 时 Neovim 先静默预热 Watcher TUI（敲需求期间 **0 token** 消耗），按下首轮回车瞬间经一次性 `<CR>` 钩子武装上岗，连 Doer 第一步读 `SKILL.md` 的授权弹窗也能无缝接管、零死锁。
   - **只点单次放行、红线 Fail-Closed**：Watcher 严格按 `auto` / `allow_all` / `conservative` 策略只选 **Allow once / Yes**（绝不点永久“Always allow”）；遇到 `rm -rf`、`git push`、凭据密钥、越界写文件或架构歧义立即停下记录原因，留给人类拍板。
   - **单步验收接力 + 阅后即焚日志**：每步先验证真实 diff 与测试再推下一步；Watcher 独占写入仓库外隔离的 Handoff Log，退出 Latchkey 时询问 **Discard (delete)** 或 **Save as...**（直接 `:qa` 时自动清理，不留垃圾）。
   - *实践建议*：把无需交互确认即可直接执行 shell 命令的 CLI（如搭配快速模型的 `pi`）指派给 `watcher`，可避免值班员自身触发嵌套权限弹窗并降低响应延迟。
3. **务实实质性与四档分诊** — 内置 `engineering-principles`、`sdd`、`audit` Skills 要求所有发现必须有真实代码证据与实际影响，严禁为极端理论边缘场景堆砌“解药比病更毒”的防御样板。
4. **100% 复用 Runtime 与 CLI 解耦元数据** — 所有终端 Buffer、CLI 进程、`skill_prefix` / `skill_dir` 元数据与跨 Agent RPC（`$AGENT_BUFFER_CLI`）完全经由 `agent-buffer.nvim` 公开 API 运行，零重复实现、零 CLI 硬编码耦合。
5. **统一环境变量契约** — 原生 Skill 启动时注入 `AVIM_AGENT_ROLE`、`AVIM_WORKFLOW`、`AVIM_WORKFLOW_MODE`、`AVIM_PROFILE`、`AVIM_AUDIT_PATH`（`/audit` 专用）及 `AVIM_LATCHKEY_{DOER,WATCHER,POLICY,MAX_STEPS,LOG}`（`/latchkey` 专用）；配合 aVim 时还会经 `agent-buffer.set_env` 注入 `AVIM_ROLES_FILE` 与 `AVIM_ROLE_{MAIN,WORKER,HELPER,AUDITOR}`（独立使用时自动回退 `AGENT_BUFFER_PROFILE`）。

## 开源协议

MIT
