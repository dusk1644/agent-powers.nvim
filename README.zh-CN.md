# agent-powers.nvim

一个面向 Neovim **0.13+** 的轻量 **Spec-Driven, Audit-Centered** Agent 工作流工具包，构建于
[agent-buffer.nvim](https://github.com/pyman666/agent-buffer.nvim) 之上。

[English](./README.md)

## 为什么是「SDD + 零上下文收敛审计」，而不是花哨的多角色编排

在真实 AI 研发实践中，真正的瓶颈从来不是写代码的速度，而是**写之前是否想清楚边界**，以及**写完后能否摆脱确认偏误发现真实缺陷**：

- **先探索再定规格（SDD）**：把人类注意力集中在前期，共创带明确目标、Non-Goals、边界和可验收标准的 `spec.md`。
- **单 Agent 持续实现**：拒绝碎片化的 Orchestrator/Subagent 传话损耗，让一个主力 Agent 保持连贯上下文完成编码与自测。
- **多轮零上下文独立审计直到收敛（Fresh-Context Audit）**：每次审计都**物理新开一个零历史上下文的只读 Agent 会话**（检测到 ≥2 个 CLI 时优先自动选用异构模型），绑定当前 Git 代码快照并生成 `audit-round-1.md`、`audit-round-2.md`……发现真问题后用 `:AgentPowersRework` 回到实现层修复，再开新一轮全新零上下文审计，直到独立审计结果收敛再由人批准交付。

## 内置工作流

- **`sdd`** *(默认)*：`spec` → `implement` → `audit` *（内置多轮 Fresh-Context 审计与 Rework 收敛闭环）*
- **`audit`**：`audit` → `fix` → `reaudit` *（直接对现有代码/Diff 进行多轮零上下文独立审计与修复收敛）*
- 同时支持在 `workflows = { ... }` 中声明任意自定义线性工作流。

## 设计原则

- **100% 复用 Runtime** — CLI 进程、Terminal Buffer 与 RPC 全部留在 `agent-buffer.nvim`。
- **绝不内化 Git 引擎** — 不在工作流插件里实现 Git UI 或 Diff 引擎，Git 操作交由 CLI Agent 与 `git` CLI。
- **物理级清零上下文** — 每轮 `:AgentPowersAudit` 都会派生全新隔离的 Agent Buffer，无历史对话包袱，并自动记录当前代码快照 ID。
- **证据驱动与人工门禁** — 所有产物为原生 Markdown（`spec.md`、`audit-round-N.md`），未执行阶段不可跳过，人类始终掌握最终决策权。
- **内置三套聚焦 Skills** — 提供 `agent-powers-spec`、`agent-powers-implement`、`agent-powers-audit`，支持防覆盖同步（`:AgentPowersSyncSkills`）。

## 安装（lazy.nvim）

```lua
{
  "pyman666/agent-powers.nvim",
  dependencies = { "pyman666/agent-buffer.nvim" },
  opts = {
    default_workflow = "sdd", -- "sdd" 或 "audit"（或自定义工作流名）
    default_audit_angle = "all", -- "all" | "spec_compliance" | "correctness" | "regression" | "architecture" | "security"
    roles = {
      main = nil,    -- 默认取 agent-buffer 的 default_profile
      auditor = nil, -- 多 CLI 时自动挑选与 main 不同的异构模型
    },
    workflows = {},
  },
}
```

## 命令一览

| 命令 | 说明 |
|---|---|
| `:AgentPowersStart[!] [goal]` | 启动默认 `sdd` 工作流（`!` 弹出工作流选择器） |
| `:AgentPowersWorkflow [name]` | 选择或启动 `sdd`、`audit` 或自定义线性工作流 |
| `:AgentPowersStatus` | 打开可视化 Spec & Audit 状态板（含历史审计轮次与快照） |
| `:AgentPowersRun[!] [stage]` | 运行当前阶段（`!` 重启运行中阶段） |
| `:AgentPowersAudit [angle]` | 开启新一轮 **Fresh-Context 独立审计**（`audit-round-N.md`，可指定审计视角） |
| `:AgentPowersRework[!]` | 将审计发现打回 `implement`/`fix` 阶段修复（`!` 立即启动 Agent） |
| `:AgentPowersMarkReady` | 标记当前阶段就绪进入人工审批门禁 |
| `:AgentPowersApprove[!]` | 通过当前人工门禁（`!` 同时启动下一阶段） |
| `:AgentPowersFocus [stage]` | 聚焦指定（或当前）阶段的 Agent Buffer |
| `:AgentPowersStop[!]` | 暂停（`!` 终止）工作流由人工接管 |
| `:AgentPowersResume` | 恢复暂停的工作流 |
| `:AgentPowersSyncSkills[!] [scope]` | 同步内置 Skills（`all`/`agents`/`claude`/`project`；`!` 先备份再覆盖冲突） |
| `:checkhealth agent-powers` | 检查 Runtime、角色映射、Skills 同步状态与当前运行 |

## 开源协议

MIT
