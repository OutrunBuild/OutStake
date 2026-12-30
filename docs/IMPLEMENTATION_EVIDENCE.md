# OutStake Implementation Evidence

Implementation Evidence（实现证据）层记录当前 revision 的实际代码、测试、脚本、部署产物与 gate/CI 验证结果。文档分层与冲突状态机真源见 [docs/ARCHITECTURE.md §4](ARCHITECTURE.md#4-文档分层doc-layering)；验证 profile 与 checker 细节见 [docs/VERIFICATION.md](VERIFICATION.md)；ADR 机制见 [docs/adr/README.md](adr/README.md)；规范索引见 [docs/spec/README.md](spec/README.md)。

## 1. 层定位：证据不是第二真源

- 范围：`src/**`、`test/**`、`script/**`（不含 `script/harness/**`）、`deployments/**` 与 gate/CI/编译/测试/lint 命令输出。
- 产品应然规则由 Product Truth 层承载（`docs/spec/**` 及 `.harness/policy.json` `product_truth_root_docs`）；流程与阻断由 Harness Contract 层承载（`.harness/policy.json`、`script/harness/gate.sh`）。
- 规范与实现语义冲突构成 conformance failure，只能按 [docs/ARCHITECTURE.md §4.3](ARCHITECTURE.md#43-冲突状态机fail-closed) 的两条合法出口处理；代码、测试或 gate 通过均不得自动覆盖规范。
- `docs/adr/**` 属 Git-tracked Decision 层（`local_only: false`），可引用代码；开源 Solidity 代码保持单向隔离，不得引用 `docs/` 或 `ADR`（由 `script/harness/check-code-containment.sh` 强制）。

## 2. 机器证据入口与局限

- 入口汇总见 [docs/VERIFICATION.md](VERIFICATION.md)（`gate.sh`、`check-spec-anchors.sh`、`check-adr.sh`、`check-code-containment.sh`、`check-prose-invariants.sh`、`test_mapping` 与 `spec_ownership`）。
- 锚点解析为 `current` 仅证明文件存在且符号可在 import closure 内解析，不证明语义一致或行为正确；`stale` 为 baseline 容忍的存量条目（shrink-only），不得视为已验证事实。
- `fast` 仅覆盖变更映射测试，完整回归与 Slither 需 `full`/`ci`；任何 gate 通过均不替代人类批准、Decision 记录或 `spec-reviewer` 结论。
- 外部协议实时状态、oracle 读数与线上配置无法仅由本地仓库证明，边界见 `docs/spec/yield/oracles-and-integrations.md` 与 `docs/deployment.md`。
