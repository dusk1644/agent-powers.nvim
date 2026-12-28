# agent-powers.nvim

**面向 Neovim 0.13+ 的生产级 AI Agent 工作流工具包——开箱内置 SDD、Fresh-Context Audit 与 LLM Wiki。**

构建于 [agent-buffer.nvim](https://github.com/dusk1644/agent-buffer.nvim) 之上。

> **Specify deeply. Implement continuously. Audit independently.**（充分定义，持续实现，独立审计。）

[English](./README.md)

---

市面上的 AI 工作流工具大多热衷于包装脆弱的“多 Agent DAG 自动派活编排器”，但一进入真实工程仓库，很快就会崩塌于**上下文碎片化、作者确认偏误、盲审污染与过度防御式补丁膨胀**。

**`agent-powers.nvim` 选择了截然相反的工业级路线。** 它沉淀自真实的多轮 AI 工程闭环实战，不做黑盒自治玩具，而是一套**可验证、可追溯、可收敛的工程质量工作流工具包**——让 CLI Coding Agent 产出的每一行代码与每一篇知识，都真正**更容易被验证、审查和信任**。

## 工业级实战沉淀：为什么大多数 AI 工作流在真实工程里会失效

`agent-powers.nvim` 的每一项核心机制，都直接对应真实工程闭环中反复踩出来的硬坑：

### 1. 测试全绿是底线，绝不等于没有真实缺陷
在真实重构中，极易出现“自动化测试套件 100% 全绿，却在真实调用路径上遗留陈旧跨模块调用、默认/`nil` 参数回退崩溃或架构边界漂移”的情况。
- `agent-powers.nvim` 明确区分**1 秒级确定性测试**（锁死机械不变量）与**独立全项目静态推理盲审**（捕捉测试套件结构性盲区里的跨模块调用缺陷、架构退化与文档-代码偏差）。

### 2. `Fresh Context ≠ Blind Context`：物理级三层上下文隔离
仅仅清空聊天记录（`/clear`）**远远不够**。自主型 CLI Agent 天生会扫描工作区——只要上一轮审计报告或跟踪日志留在仓库里，它就会顺手读进去，瞬间被旧结论锚定，把“独立审计”退化成“复读上轮意见”。

`agent-powers.nvim` 在机制层强制落地**三层上下文分离**：

| 上下文层级 | 是否提供给审计员 | 工程原因 |
|---|---|---|
| **项目真相文档与已裁决架构决策**（`README.md`、`spec.md`/`product.md`、`architecture.md`、`checklist.md`、`decisions/*.md`、`wiki/schema.md`） | **提供** | 定义正确性标准与长期设计取舍，防止每轮盲审反复推翻已拍板决策 |
| **当前真实代码、笔记库与可运行测试** | **提供** | 客观审计对象与可复现证据 |
| **历史审计报告、审计过程日志与跨会话记忆** | **物理隔离排除** | 默认隔离存放在仓库外（`audit_storage = "state"` → `stdpath("state")/agent-powers/audits/<hash>/`），同时从文档自动发现与 Git 快照中动态剔除 |

### 3. 单主力持续上下文 > 碎片化多 Agent 传话编排
把实现拆成 Planner → Coder → Subagent 多段传话，只会制造上下文断层与接口理解损耗。
- **持续主力（`main`）**：`spec → implement → rework`（以及 `wiki` 的 `ingest → query → rework`）始终复用同一个存活的原生终端 Buffer，经由 `agent-buffer.nvim` 零拷贝投递指令，保持完整架构上下文。
- **物理隔离审计（`auditor`）**：每轮 `:AgentPowersAudit`（或 `wiki` 的 `lint`）强制派生全新、零历史的隔离会话——通过只读指令约束并配合退出/门禁时的工作树篡改自动检测（建议同时搭配各 CLI 的只读权限模式）；本机安装了 2 个及以上 CLI 时自动挑选**异构模型**（例如 `claude` 写、`codex` 审），从物理上击穿作者确认偏误。

### 4. 产品哲学四档分诊 + 务实实质性纪律（绝不让“解药比病更毒”）
缺乏约束的 AI 审计极易掉进一个臭名昭著的工程陷阱：审计 AI 钻牛角尖挖出极其隐晦的理论边缘漏洞，实现 AI 照单全收堆上大量防御代码——**结果新增的防御复杂度本身引入的新漏洞面，远大于原本那个极低概率边缘问题的真实风险**。
- **审计侧务实实质性**：沿三个观察层次（**产品与方向 → 架构与结构 → 简洁性、一致性与实现质量**）全量审视；干净的维度留空不凑数，在内置 Prompt 与 Skill 层面明确禁止钻牛角尖挑刺极端理论场景、禁止提出“防御成本与新 Bug 风险大于原问题”的过度设计，每条发现必须给出代码证据、项目级影响与收益/成本/风险。
- **修复侧四档分诊**：主力 Agent 动代码前，必须把每条发现按产品哲学归入四桶并输出分诊表：
  1. **结构性修复 / 简化**（从根因消除复杂度）
  2. **真 Bug 最小局部修复**（精准修复真实用户路径缺陷）
  3. **收缩承诺 / 对齐文档**（*Complexity Must Pay Rent*——当防御代码引入的复杂度与新风险超过问题本身时，宁可把边界写诚实，也绝不堆防御样板）
  4. **带证据拒绝**（误报、理论过度防御或损害核心差异化；若属长期架构取舍，直接沉淀进 `decisions/*.md`）
- **交卷前强制自审（Pre-Gate Self-Audit）**：进入人工门禁前，主力 Agent 必须自检 `git diff`——任何模块/符号重命名、拆分或删除后强制全仓库清扫残留调用方，补齐默认/`nil` 参数回退路径测试，并校验代码/文档/Prompt 的 Truth Loop 一致性。

### 5. 收敛是可解释的工程决策，而非失控的黑盒自动循环
“0 条高/中危发现”是重要参考信号，但绝不是数学证明——不同模型对严重度标尺存在差异，无人值守的一键自治循环极易在风格偏好间反复震荡烧干额度。
- 每轮审计自动绑定**内容级 Git 工作树快照哈希**，在可视化状态板（`:AgentPowersStatus`）实时呈现阶段运行耗时与 `## Convergence Assessment` 收敛摘要标签（如 `[H/M:0 · converged]`）。
- **证据预检 + 人工门禁**：`mark_ready` / `approve` 自动拦截空白模板与零改动空跑；只读审计期间一旦检测到工作树被意外改动，立即降级为 `needs_attention` 阻断放行；即便显式强制放行（`:AgentPowersMarkReady! [note]`），也会在状态板留下永久可审计记录。最终的收敛裁决权始终掌握在人类工程师手中。

### 6. 不止写代码：零膨胀原生 LLM Wiki（替代无状态 RAG）
同一套 **「编译沉淀 → 综合输出 → 零上下文盲检」** 工程范式，天然适用于个人知识库与项目研究文档。无需向量数据库、无需 MCP 服务、无需重型 Web UI，内置 `wiki` 预设直接把只读 `raw/` 原始资料持续编译成交叉链接的 Markdown `wiki/`，由 `wiki/index.md` 充当主路由表、`wiki/log.md` 记录演化时间线，并由独立 `lint` 审计员定期查杀事实冲突、死链、孤立页与知识缺口——**既是 Vim 替代 Obsidian 的个人笔记工作流，也是可落地的无 RAG 复利知识库。**

---

## 内置生产级工作流

| 预设 | 线性阶段链 | 上下文与隔离模型 | 核心适用场景 |
|---|---|---|---|
| **`sdd`** *(默认)* | `spec` → `implement` → `audit` *（可多轮盲审 + 返工收敛）* | `main` 持续上下文 + 每轮 `audit` 物理零历史隔离 | 完整功能研发、跨模块架构演进 |
| **`audit`** | `audit` → `fix` → `reaudit` *（可多轮盲审 + 返工收敛）* | 独立盲审 → `main` 四档分诊修复 → 全新上下文复审 | 存量代码库深度体检与结构性治理 |
| **`wiki`** | `ingest` → `query` → `lint` *（可多轮盲检 + 回流 `ingest`）* | 只读 `raw/` → 两步溯源编译 `wiki/`（`sources/`、`entities/`、`concepts/`、`synthesis/`、`index.md`、`log.md`）→ 物理零上下文只读盲检 | Vim-as-Obsidian 个人知识库 / 替代无状态 RAG 的项目知识库 |
| **自定义** | 声明式 `workflows = { ... }` | 任意线性阶段链，按阶段自由组合 `role`、`artifact`、`evidence`、`fresh_context` 与 `rework_stage` | 发布检查、安全审计、迁移治理等团队专属流水线 |

### Code Review 与 Full Project Audit 的分工

| 维度 | Code Review（编辑器 / Diff 界面） | Full Project Audit（`agent-powers.nvim`） |
|---|---|---|
| 关注点 | 局部改动、`git diff` 与大方向把关 | 全项目：**产品与方向 → 架构与结构 → 实现与质量** |
| 上下文 | 人类架构师快速核对本轮变更 | 独立 **Fresh-Context** 只读 Agent，零历史盲审 |
| 产物 | 快速确认 / 暂存 / 还原 / 评论回传 Agent | 快照绑定的 `audit-round-N.md`（含证据、影响、收益、成本与风险） |

## 工程底座

- **100% 复用 Runtime** — 所有 CLI 进程、Terminal Buffer、Profile 元数据与 RPC 均严格通过 `agent-buffer.nvim` 公开 API 复用。
- **零 Git UI / Diff 引擎膨胀** — 仅计算带超时与体积上限的只读工作树快照（退出回调异步计算，启动与门禁按需校验）用于审计溯源与变更检测。快照依赖 Git：非 Git 项目会明确返回无快照（`nogit`）并跳过变更检测而不伪造干净摘要；未跟踪文件仅对前 20 个做内容哈希，diff 输入上限 1 MiB。
- **会话纯净度自检** — `:checkhealth agent-powers` 与审计启动时自动检测审计 Profile 是否误配会话续聊参数（`-c` / `--continue` / `resume`）并即时告警，守住真正的零历史盲审底线。
- **原子持久化与默认零仓库污染** — 每个项目独立写入 `stdpath("state")/agent-powers/runs/<hash>.json`（临时文件原子 rename、乐观版本校验防止旧内存状态静默覆盖另一 Neovim 实例写入的新状态、损坏自动备份、重启后按存活 PID 自动纠偏），审计报告默认隔离存在 `stdpath("state")/agent-powers/audits/<hash>/`，默认不向用户 Git 仓库写入任何内部状态或审计报告（仅 `spec.md`、`wiki/` 等显式业务产物或手动开启 `audit_storage = "project"` 时才会写入项目目录）。
- **内置四套聚焦方法论 Skills** — 提供 `agent-powers-spec`、`agent-powers-implement`、`agent-powers-audit`、`agent-powers-wiki`，支持防覆盖同步（`:AgentPowersSyncSkills`）。

## 安装（lazy.nvim）

```lua
{
  "dusk1644/agent-powers.nvim",
  dependencies = { "dusk1644/agent-buffer.nvim" },
  opts = {
    default_workflow = "sdd", -- "sdd"、"audit"、"wiki" 或自定义工作流名
    default_audit_angle = "full", -- 默认全项目无预设盲审（也支持按需传临时侧重）
    audit_storage = "state", -- "state"（默认隔离存放在仓库外 state 目录）或 "project"（存放在项目根）
    -- 可选：自定义各阶段产物文件名
    -- artifacts = { spec = "spec.md", audit = "audit-round-{round}.md", wiki_log = "wiki/log.md", wiki_index = "wiki/index.md" },
    -- 可选：显式指定项目真相文档集（默认 nil 自动发现根目录、.avim/、decisions/ 与 .avim/decisions/ 下的 Markdown 文档）
    -- docs = { "README.md", "spec.md", "AGENTS.md", "checklist.md" },
    -- 可选：自动发现的排除清单与数量/体积上限
    -- exclude_docs = {},
    -- max_docs = 20,
    -- max_doc_bytes = 65536,
    -- 可选：每轮全量盲审注入的项目级审阅北极星准则
    -- audit_brief = "客观、批判性审计代码与架构，追求优雅简洁与职责边界清晰。",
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
| `:AgentPowersWorkflow [name] [goal]` | 选择或启动 `sdd`、`audit`、`wiki` 或自定义线性工作流 |
| `:AgentPowersStatus` | 打开可视化工作流状态板（阶段进度、实时耗时、历史审计轮次与收敛标签） |
| `:AgentPowersRun[!]` | 运行当前阶段（`!` 强制在新 Buffer 中重启当前阶段） |
| `:AgentPowersAudit [angle]` | 开启新一轮 **Fresh-Context 独立审计**（`audit-round-N.md`，可指定审计视角） |
| `:AgentPowersRework[!]` | 将审计/盲检发现打回 `implement`/`fix`/`ingest` 修复（`!` 立即启动 Agent） |
| `:AgentPowersMarkReady[!] [note]` | 校验阶段真实证据并进入人工审批门禁（`!` 强制放行并在状态板留下审计记录） |
| `:AgentPowersApprove[!]` | 通过当前人工门禁（`!` 同时启动下一阶段） |
| `:AgentPowersFocus [stage]` | 聚焦指定（或当前）阶段的 Agent Buffer |
| `:AgentPowersStop[!]` | 暂停（`!` 终止）工作流由人工接管 |
| `:AgentPowersResume` | 恢复暂停的工作流 |
| `:AgentPowersSyncSkills[!] [scope]` | 同步内置 Skills（`all`/`agents`/`claude`/`project`；`!` 先备份再覆盖冲突） |
| `:checkhealth agent-powers` | 检查 Runtime、角色映射、续聊参数自检、Skills 同步状态与当前运行 |

## 开源协议

MIT
