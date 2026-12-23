---
id: ADR-0001
title: Truth Source and Conformance Model
status: accepted
date: 2026-12-19
supersedes: []
superseded_by: []
---

# ADR-0001: Truth Source and Conformance Model

## Context

OutStake 的仓库工作同时包含三类容易混淆的输入：产品应当如何运行的规范、当前源码/测试/部署实际如何运行的事实，以及流程/验证/阻断的机器规则。

此前的文档模型允许在 Product Truth 正文里以内联证据标签把“已由代码证明”的断言与规范规则混写，并用段落级 tagged block 哈希 baseline 容忍历史未解析锚点。这带来三个问题：

1. 规范性规则与实现事实共享同一段正文，读者难以判断一条陈述是要求还是观测；实现变化会使 Product Truth 同时面对语义修订和证据维护两种压力。
2. 行内标签是人工维护的声明，checker 只能校验标签格式与锚点语法，无法证明语义；标签的存在反而容易被误读为规范已被证明。
3. 冲突出现时，规范与源码谁优先需要显式裁决流程；若不定义 fail-closed 出口，修复方向会随实现漂移。

OutStake 已有 harness 策略配置与门禁入口作为流程/验证的机器真源，以及 `docs/spec/**` 等产品根文档作为 Product Truth 载体。需要确定一个只依赖既有分层的真源与一致性模型。

## Decision

采用四层文档模型，并规定 Product Truth 与实现之间的一致性处理为 fail-closed：

1. **四层分工固定**：
   - Harness Contract 层：流程、路由、验证与阻断的机器真源（harness 策略配置、门禁入口、仓库入口约定、追溯与验证文档等）。
   - Product Truth 层：产品应当怎样的当前 approved revision（`docs/spec/**`、`docs/ARCHITECTURE.md`、`docs/GLOSSARY.md`、`docs/implementation-map.md`、`docs/deployment.md`）。
   - Decision 层：意图变更与架构决策记录（用户/批准计划经授权证据协议记录；持久架构决策以本地-only 的 `docs/adr/**` 记录，见 ADR-0004）。
   - Implementation Evidence 层：当前 revision 的落地证据（源码、测试、部署脚本、部署产物、gate/CI/部署输出），不是第二真源。
2. **Product Truth 只承载应然规则**：规范正文默认规范性；实现状态、测试覆盖与部署事实属于 Implementation Evidence（说明入口为 `docs/IMPLEMENTATION_EVIDENCE.md`），不写入 Product Truth 作为证据徽章或第二真源。
3. **冲突处理 fail-closed**：规范与实现语义不一致即 conformance failure；不存在自动的“spec 优先”或“src 优先”裁决。合法出口只有两条：(a) 修实现/测试以符合当前 approved 规范；(b) 由 Decision 记录意图变更 → 修订规范 → `spec-reviewer` 通过 → 同一变更集内改实现。发现冲突必须记录冲突规范条款、实现证据与判定出口。
4. **机器只阻断可机检子集**：仓库门禁负责 `spec_ownership_missing`、未豁免的缺失代码锚点、baseline 增长等检查；`spec-reviewer`、代码 review 与测试负责人工语义判断，gate 不宣称自动检测语义 mismatch。
5. **代码引用是追溯链接不是证据标签**：Product Truth 中的源文件符号锚点由 anchor checker 校验解析；不再使用行内证据标签或段落级哈希 baseline。baseline v2 只保留 `unresolved_anchors`，流程约定 shrink-only，新增条目需要显式批准并受 `spec_baseline_growth` 阻断。

## Consequences

- 规范评审必须区分规范性语言与实现事实；实现事实不应继续堆入 Product Truth，而应落到代码、测试、部署产物或实现证据入口。
- anchor checker 的 `current` 仅表示文件和符号可解析，不表示语义正确；语义一致性由测试、`spec-reviewer` 和代码 review 共同证明。
- 冲突不再被静默吸收：任何规范-实现不一致会阻断当前工作，直到选择并记录两条出口之一。
- 移除行内标签和段落级 baseline 简化了 checker 与 baseline（v2 仅 `unresolved_anchors`），但要求文档作者只写可验证的代码引用；无法解析的引用会阻断。
- gate 阻断范围仍限于机器可检查项，不能替代人类对风险、资金流和权限语义的批准。

## Alternatives considered

- **保留行内证据标签并扩展 checker**：否决；标签无法证明语义，只增加双份维护面，且容易被误读为规范真源。
- **规范优先（spec-wins）自动裁决**：否决；实现偏差可能是规范本身过时或错误，自动偏向规范会阻止通过 Decision 修正规范。
- **源码优先（src-wins）自动裁决**：否决；实现可能违反安全或业务规则，自动偏向源码会绕过审查与批准。
- **把实现事实继续写在 Product Truth 并靠人工维护**：否决；导致历史事实与当前要求混杂，且无法可靠阻断陈旧断言。

## References

- `docs/ARCHITECTURE.md` §4（文档分层、规范文本分类与冲突状态机）
- `docs/IMPLEMENTATION_EVIDENCE.md`
- `docs/VERIFICATION.md`
- `docs/adr/README.md`
- `docs/adr/0002-normative-specs-and-implementation-evidence.md`
