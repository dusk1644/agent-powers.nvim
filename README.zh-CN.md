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
| **`latchkey`** | `/latchkey [auto\|allow_all\|conservative]`（Codex 为 `$latchkey`） | 放行策略：`auto` *（默认）* / `allow_all` / `conservative` | 值班 `watcher` 盯防干活 `doer`（默认回退 `helper` + `main`），单步验收 + 弹窗按策略代批 + 仓库外隔离交接日志（`AVIM_LATCHKEY_LOG`） | 无人值守多步接力与离席弹窗值班 |
| **`wiki`** | `/wiki`（Codex 为 `$wiki`） | 单 Agent 持续会话 | 只读 `raw/` → 交叉链接 `wiki/` + `INDEX.md`，直接用 Git 历史与 `git diff` 追踪演化 | Vim-as-Obsidian 个人知识库 / 替代无状态 RAG 的项目知识库 |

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

## 声明式用户工作流（`workflow.json` + `SKILL.md`）

在 `user_workflows_dir` 下放置 `<name>/workflow.json` + `<name>/SKILL.md`（或通过 `/workflow` 引导创建）。`workflow.json` 严格校验以下 7 个白名单字段（未知键会报错拒绝；禁止与 `sdd`、`audit`、`latchkey`、`wiki`、`workflow`、`engineering-principles`、`buffer` 及 `extra_skill_dirs` 中已有 Skill 同名）：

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

1. **物理级零上下文盲审（`Fresh Context ≠ Blind Context`）** — 每次 `/audit` 强制以 `fresh = true` 派生隔离会话（自动剥离 `-c` / `--continue` / `resume` 续聊参数），多 CLI 环境自动优先异构模型，并默认将审计报告路径（`AVIM_AUDIT_PATH`）隔离在仓库外 `stdpath("state")/agent-powers/audits/<hash>/`，避免历史报告污染后续盲审。
2. **务实实质性与四档分诊** — 内置 `engineering-principles`、`sdd`、`audit` Skills 要求所有发现必须有真实代码证据与实际影响，严禁为极端理论边缘场景堆砌“解药比病更毒”的防御样板。
3. **100% 复用 Runtime** — 所有终端 Buffer、CLI 进程与跨 Agent RPC（`$AGENT_BUFFER_CLI`）完全经由 `agent-buffer.nvim` 公开 API 运行，零重复实现。
4. **统一环境变量契约** — 原生 Skill 启动时注入 `AVIM_AGENT_ROLE`、`AVIM_WORKFLOW`、`AVIM_WORKFLOW_MODE`、`AVIM_PROFILE` 及 `AVIM_AUDIT_PATH`（`/audit` 专用）；配合 aVim 时还会经 `agent-buffer.set_env` 注入 `AVIM_ROLES_FILE` 与 `AVIM_ROLE_{MAIN,WORKER,HELPER,AUDITOR}`（独立使用时自动回退 `AGENT_BUFFER_PROFILE`）。

## 开源协议

MIT
