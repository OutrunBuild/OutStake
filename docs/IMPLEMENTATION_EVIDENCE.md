# OutStake Implementation Evidence

本文档说明 Implementation Evidence（实现证据）层的定位、文档中的代码引用约定、机器证据入口与局限。文档分层与冲突状态机真源见 [docs/ARCHITECTURE.md §4](ARCHITECTURE.md)；验证 profile 与命令入口见 [docs/VERIFICATION.md](VERIFICATION.md)；架构决策记录索引位于本地-only 的 `docs/adr/README.md`（gitignored，不随仓库分发）；规范集与规范语言约定见 [docs/spec/README.md](spec/README.md)。

## 1. 层定位：证据不是第二真源

Implementation Evidence 层记录当前 revision 实际如何实现与验证，范围包括：

- 源码：`src/**`
- 测试：`test/**`
- 部署与支撑脚本：`script/**`（不含 `script/harness/**`）
- 部署产物与配置：`deployments/**` 及相关配置产物
- gate、CI、编译、测试、lint、部署命令输出

Implementation Evidence 是“现在实际怎样”的落地证据，不是产品应当怎样的第二真源：

- 产品应然规则由 Product Truth 层承载（`docs/spec/**` 与 policy `orchestration_rules.spec_anchors.product_truth_root_docs` 列出的根文档）。
- 流程、路由、验证与阻断由 Harness Contract 层承载（`.harness/policy.json`、`script/harness/gate.sh` 及同层文件）。
- 规范与实现语义不一致构成 conformance failure，必须按 [docs/ARCHITECTURE.md §4.3](ARCHITECTURE.md) 的两条合法出口处理；不得以源码、测试或部署产物自动覆盖规范，也不得静默偏向任一侧。
- 代码、测试、部署产物或 gate 通过都不能自行升级为规范真源。本文档只是该层的说明与索引，不复制实现事实成第二真源。
- 架构决策记录（ADR）属于 Decision 层，是本地-only store（`docs/adr/**` 被 `.gitignore` 忽略，不提交、不推送、不随仓库分发；见 `docs/adr/README.md` 与 ADR-0004）。ADR 不是规范，也不是实现证据映射，不得引用代码（不得出现源码 / 测试 / 脚本路径、Solidity 文件名或代码锚点），只引用 `docs/**` 文档与其他 ADR。

## 2. 文档代码引用约定

- Product Truth 文档中的 `File.sol::<symbol>`（测试写作 `*.t.sol::<test>`）仅作可追溯性链接，不是行内证据标签，也不要求给段落或行添加标签或徽章。
- 规范正文默认规范性（见 [docs/spec/README.md §2](spec/README.md)）；实现状态、测试覆盖与部署事实属于 Implementation Evidence，不写入 Product Truth 正文作为行内证据断言。
- 缺口 / 状态标记 `[目标规范]`、`[未知]`、`[已知缺口]` 的段落视为跳过段，不参与代码引用校验；详见 [docs/ARCHITECTURE.md §4.2](ARCHITECTURE.md) 与 [docs/spec/README.md §2.2](spec/README.md)。
- 代码引用校验范围为 `docs/spec/**/*.md` 与 policy `orchestration_rules.spec_anchors.product_truth_root_docs` 列出的根文档（当前为 `docs/ARCHITECTURE.md`、`docs/GLOSSARY.md`、`docs/implementation-map.md`、`docs/deployment.md`）；fenced code block 内文本不参与锚点提取。
- 引用解析遵循 fail-closed 路径规则、policy `external_allowlist` 与 import closure；被引 `*.t.sol` 的 `test` / `invariant` 符号必须在被引文件内声明。状态 `current` / `stale` / `missing` 由 `script/harness/check-spec-anchors.sh` 派生而非手写；baseline v2 仅记录 `unresolved_anchors`。

## 3. 机器证据入口

- 文档代码引用校验：
  - `bash script/harness/check-spec-anchors.sh --json`
  - 输出 `anchors: [{doc, anchor, status}]`、`violations` 与 `checked_anchors`；未豁免的 `missing` 引用以非零退出。
  - 正常模式退出码 1 表示存在未豁免 `missing`，退出码 2 表示配置/基线/输入错误。
- 验证 gate：
  - `bash script/harness/gate.sh --profile fast`
  - 当前本地完成默认使用 `fast`；在 `spec_anchors.enabled=true` 且 `hard_block_on_broken=true` 时，锚点校验失败产生 `spec_anchor_broken` 并阻断 verdict。gate 同时输出 `adr_status`（`pass` / `fail` / `skipped`）：policy `orchestration_rules.adr.local_only=true` 且本地 ADR 目录缺失时输出 `skipped` 并跳过 ADR 要求；仅在本地 ADR store 存在时，命中 policy `adr.required_paths` 且无 ADR 变更才报告 `adr_required_missing`。ADR 治理与 `code_reference`（ADR 不得引用代码）见本地-only 的 `docs/adr/README.md`。其余 profile 与命令表见 [docs/VERIFICATION.md](VERIFICATION.md)。
  - `--classify-only --planned-files <path> ...` 用于编辑前路由；`--changed-files <path> ...` 用于真实变更验证。
- policy 映射：
  - `orchestration_rules.spec_ownership`：将变更的 Solidity 文件按首匹配规则映射到所需规范文档；gate 派生 `required_spec_docs` 与 `doc_round_required`，未匹配的 `src/**/*.sol` / `script/**/*.sol` 产生 `spec_ownership_missing`。
  - `test_mapping`：按源码路径分组映射 `change_tests`（变更相关测试）与 `evidence_tests`（证据测试）；`fast` profile 使用该映射选择 targeted tests。
- 其他实现证据：`forge build`、`forge test`（unit / fuzz / invariant / fork）、`forge fmt --check`、`npx solhint`、coverage、slither，以及部署脚本输出与 `deployments/**` 产物；入口与 profile 选择以 [docs/VERIFICATION.md](VERIFICATION.md) 为准。

## 4. 局限

- 锚点解析成功（`current`）只证明文件存在且符号可在被引文件或其 import closure 中解析，不等于语义一致，也不证明行为正确。
- `stale` 是 baseline 容忍的存量未解析条目，不能当作当前已验证事实；baseline 流程约定 shrink-only，新增条目受 `spec_baseline_growth` 守卫与显式批准约束。
- anchor checker 只做机械引用校验，不检测规范-实现语义 mismatch、不变量违反、权限错误或经济假设偏差；这些需要测试、`spec-reviewer`、代码 review 与相应 gate profile 共同覆盖。
- `fast` 只覆盖当前变更与映射测试；完整 suite、coverage、slither 等需要 `full` / `ci` profile；任何 profile 通过都不替代人类批准、Decision 记录或 `spec-reviewer` 结论。
- ADR store 是本地-only / gitignored 的：clean clone、CI 与发布环境没有 `docs/adr/` 时，ADR 校验跳过（`adr_status=skipped`），`adr_required_missing` 也不触发；远程仓库没有 ADR 审计历史，本地 ADR 目录需自行备份。ADR 文件不得引用代码，只能引用 `docs/**` 文档与其他 ADR；代码包含性检查仍独立强制代码不得引用 ADR/docs。
- 外部协议、oracle 实时读数、跨链端点与真实线上配置无法仅由本地仓库证明，其边界见 `docs/spec/yield/oracles-and-integrations.md` 与 `docs/deployment.md` 等文档。

## 5. 相关入口

- [docs/VERIFICATION.md](VERIFICATION.md)
- [docs/ARCHITECTURE.md §4](ARCHITECTURE.md)
- `docs/adr/README.md`（本地-only / gitignored，不随仓库分发）
- [docs/spec/README.md](spec/README.md)
- [docs/TRACEABILITY.md](TRACEABILITY.md)
