# OutStake 规范集索引

本文档是 `docs/spec/` 的入口索引，列出全部规范文档及其职责，并定义规范正文的语言与代码引用约定。

文档分层、规范文本分类、冲突状态机与 ADR 机制的真源见 [docs/ARCHITECTURE.md §4](../ARCHITECTURE.md)；术语定义见 [docs/GLOSSARY.md](../GLOSSARY.md)；实现证据说明见 [docs/IMPLEMENTATION_EVIDENCE.md](../IMPLEMENTATION_EVIDENCE.md)；架构决策记录索引位于本地-only 的 `docs/adr/README.md`（gitignored，不随仓库分发）。

## 1. 规范集索引

### 跨模块（`docs/spec/` 根）

| 文件 | 职责 |
| --- | --- |
| [protocol.md](protocol.md) | 系统目标、当前范围、暂停与滑点下界、跨链可用性与跨仓库接线约束 |
| [common-foundations.md](common-foundations.md) | 公共基础规则、单位模型、id 不变量、Pause 与 OFT 边界、rate limiter 与换算校验语义 |
| [access-control.md](access-control.md) | 权限模型与访问控制边界 |

### 仓位（`position/`）

| 文件 | 职责 |
| --- | --- |
| [position/accounting.md](position/accounting.md) | minter-cap 账务、Position 债务与计息数学、汇率换算、redeem 双腿销债、错误与事件真源 |
| [position/state-machines.md](position/state-machines.md) | stakeForGenesis 与 redeem 生命周期、参数 setter 状态机、pause 影响 |

### PSM（`psm/`）

| 文件 | 职责 |
| --- | --- |
| [psm/peg-stability-module.md](psm/peg-stability-module.md) | PSM 合约结构与部署绑定、兑换与费率、cap、储备侧账务与 minter 豁免、错误与不变量 |

### 路由（`router/`）

| 文件 | 职责 |
| --- | --- |
| [router/router-and-user-flows.md](router/router-and-user-flows.md) | token/SY 转换、genesis 双路径与组合入口、preview 与滑点边界、测试验收清单 |

### USR（`usr/`）

| 文件 | 职责 |
| --- | --- |
| [usr/usr-vaults.md](usr/usr-vaults.md) | USR vault 计息模型、硬预算 fail-safe、无回收保证、参数边界与不变量验收 |

### 收益与 Oracle（`yield/`）

| 文件 | 职责 |
| --- | --- |
| [yield/yield-adapters.md](yield/yield-adapters.md) | SY adapter 统一规则、错误面、adapter 全集、证据矩阵与集成边界 |
| [yield/oracles-and-integrations.md](yield/oracles-and-integrations.md) | oracle 集成边界、外部依赖、当前 product integration surface 与 Evidence Rules |

## 2. 规范语言与代码引用约定

### 2.1 规范正文默认规范性

- `docs/spec/**` 规范正文默认具有规范性，使用规范性关键词：`必须`（MUST）、`不得`（MUST NOT）、`应当`（SHOULD）、`不应`（SHOULD NOT）、`可以`（MAY），语义对齐 RFC 2119 / RFC 8174。
- 规范规则不需要行内规范性标签或行内证据徽章；禁止使用行内证据标签。规则是否具约束力由其规范措辞与所在规范文档决定，而非由标签声明。
- 实现状态、测试覆盖、部署产物与 gate/CI 结果属于 Implementation Evidence 层，不是第二真源；说明与机器入口见 [docs/IMPLEMENTATION_EVIDENCE.md](../IMPLEMENTATION_EVIDENCE.md)。实现事实不写入规范正文作为行内证据断言。

### 2.2 缺口与状态标记

- `[目标规范]`：目标规则，尚未成为当前一致性要求。
- `[未知]`：尚未确定的规范缺口。
- `[已知缺口]`：已知但当前未覆盖的规范缺口。
- 上述标记不构成当前一致性要求。段落含任一标记时视为跳过段，`script/harness/check-spec-anchors.sh` 不对该段内的代码引用做校验；标记不替代规范语义评审。
- 环境事实不写入规范正文；真实部署与环境值由部署产物或 [docs/deployment.md](../deployment.md) 等运维文档承载。

### 2.3 代码引用仅作可追溯链接

- 规范中的 `File.sol::<symbol>`（测试写作 `*.t.sol::<test>`）是代码可追溯性引用，不是行内证据标签，也不宣称语义已由代码证明。
- `script/harness/check-spec-anchors.sh` 校验所有非跳过段落中的代码引用；范围是 `docs/spec/**/*.md` 加 policy `orchestration_rules.spec_anchors.product_truth_root_docs` 列出的根文档，fenced code block 不参与提取。
- 校验状态 `current` / `stale` / `missing` 由 checker 派生而非手写；baseline v2（`script/harness/spec-anchors-baseline.json`）仅记录 `unresolved_anchors`，流程约定 shrink-only，增长受 gate `spec_baseline_growth` 守卫。
- 引用应指向实际承载该行为的源码或测试文件；路径与符号解析遵循 fail-closed、external allowlist 与 import closure 规则，完整规则见 [docs/ARCHITECTURE.md §4.2](../ARCHITECTURE.md)。
- ADR 属 Decision 层架构决策记录，不是规范正文，也不参与规范集索引；ADR store 为本地-only（`docs/adr/**` 被 `.gitignore` 忽略，不提交、不推送远程，clean clone/CI 缺失时 ADR 检查跳过并输出 `adr_status=skipped`）。ADR 文件不引用代码（不得出现源码 / 测试 / 脚本路径、Solidity 文件名、扩展名为 `.sh` / `.py` / `.js` / `.ts` 的裸脚本文件名或代码锚点），只引用 `docs/**` 文档与其他 ADR；checker 以 `code_reference` 强制。代码仍不得引用 ADR 或 docs，开源代码注释保持自包含。

## 3. 相关真源

- 文档分层、冲突状态机与 ADR 机制：[docs/ARCHITECTURE.md](../ARCHITECTURE.md)
- 术语表：[docs/GLOSSARY.md](../GLOSSARY.md)
- 实现证据说明与机器入口：[docs/IMPLEMENTATION_EVIDENCE.md](../IMPLEMENTATION_EVIDENCE.md)
- 架构决策记录索引（本地-only，不随仓库分发）：`docs/adr/README.md`
- 验证与 gate profile：[docs/VERIFICATION.md](../VERIFICATION.md)
- 控制文件与产物位置：[docs/TRACEABILITY.md](../TRACEABILITY.md)
