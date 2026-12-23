# Security And Approvals

## 1. 安全审阅边界

- **可输出**：风险、触发条件、后果、证据、可选修复方案、建议补充的测试。
- **禁止**：以 review 名义改写产品需求或仓库规则；未经人工确认改变资金流约束、权限边界，或扩大 owner（四 setter 与 pause/UUPS）、uAsset minter 台账、genesis launcher 门或其他特权角色职责。

## 2. 判定分类

- **允许直接修复**：明确算术错误、访问控制漏洞、与既有 spec 明显冲突的行为错误、存储布局冲突、缺失既有对外行为事件。
- **必须升级给 `main-orchestrator` / 人工确认**：任何改变业务语义、资金流、claim/settlement/mint cap/liquidity、收益归属、权限边界、升级模型或外部协议依赖边界的建议（例如更保守的资金流约束、预留新状态机、延迟改即时、顺手扩大特权角色职责）。确认前只能输出待确认决策点，实现角色不得默认落地。

## 3. 冲突优先级

若某条 review 建议与本文件或 `AGENTS.md` / `.harness/policy.json` 冲突，以 `AGENTS.md`、`.harness/policy.json` 及本文件为准。
