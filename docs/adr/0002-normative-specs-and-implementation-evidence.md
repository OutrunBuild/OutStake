---
id: ADR-0002
title: Normative Specs and Implementation Evidence
status: accepted
date: 2026-12-19
supersedes: []
superseded_by: []
---

# ADR-0002: Normative Specs and Implementation Evidence

## Context

OutStake 的规范文档需要同时服务两类读者：实现者需要可判定的行为规则，评审者需要知道实现当前证明了什么。此前的行内证据标签模型把“应该怎样”和“已经怎样”写在同一条目里，导致规范修改、实现修改与证据维护互相耦合。

仓库已有 anchor checker 校验文档中的代码引用，并已有门禁入口与 harness 策略配置承载验证和映射规则。需要明确规范语言本身的标准、缺口标记的语义、代码引用的角色以及实现证据的归属，避免规范正文退化为实现现状的描述。

规范正文没有统一使用规范性关键词时，读者无法区分强制规则、建议与背景说明；同时，若把实现状态文本直接写入规范，任何代码改动都可能迫使规范同步更新，进而模糊规范修订与实现修复的边界。

## Decision

采用以下规范语言与实现证据边界：

1. **Product Truth 正文默认规范性**：规范规则使用 `必须`（MUST）、`不得`（MUST NOT）、`应当`（SHOULD）、`不应`（SHOULD NOT）、`可以`（MAY），语义对齐 RFC 2119 / RFC 8174；规范正文不要求行内规范性标签或证据徽章。规范规则的修改只能通过规范修订流程完成。
2. **缺口与状态标记独立**：
   - `[目标规范]` 表示目标规则，尚未成为当前一致性要求；
   - `[未知]` 表示尚未确定的规范缺口；
   - `[已知缺口]` 表示已知但当前未覆盖的规范缺口。
   含任一标记的段落视为跳过段，anchor checker 不校验该段内的代码引用；标记不豁免规范语义评审。环境事实不写入规范正文，真实部署或环境值由部署产物或运维文档承载。
3. **代码引用只作可追溯性链接**：规范正文中的源文件符号引用（测试写作测试符号引用）不携带证据标签，也不宣称语义已证明。anchor checker 校验所有非跳过段落中的引用，范围覆盖 `docs/spec/**/*.md` 与策略 `orchestration_rules.spec_anchors.product_truth_root_docs` 列出的产品根文档，并跳过 fenced code block。
4. **校验语义与 baseline v2**：引用解析遵循 fail-closed 路径规则、策略 `external_allowlist` 与 import closure；被引测试文件的测试符号必须在文件内声明。状态 `current` / `stale` / `missing` 由 checker 派生而非手写；baseline v2 仅包含 `unresolved_anchors`，不再有行级或段落级哈希条目；baseline 增长受 `spec_baseline_growth` 守卫，流程约定 shrink-only。
5. **Implementation Evidence 不是第二真源**：源码、测试、部署脚本、部署产物以及 gate/CI 输出归 Implementation Evidence 层，入口说明见 `docs/IMPLEMENTATION_EVIDENCE.md`。策略 `orchestration_rules.spec_ownership` 将源码范围映射到规范文档，gate 派生 `required_spec_docs` / `doc_round_required`；策略 `test_mapping` 映射变更测试与证据测试。机器证据只支持实现事实判断，不能覆盖 Product Truth。
6. **规范集索引**：`docs/spec/README.md` 作为规范集入口，列出实际规范文件与职责，并汇总本 ADR 确定的规范语言与代码引用约定。

## Consequences

- 规范评审必须检查规范性用词与缺口标记是否准确；未使用规范性关键词的陈述不能依赖行内标签获得规范性。
- 代码引用解析失败（在 hard-block 配置下）会阻断 gate，并可能使锚点进入 baseline；`current` 只证明符号可解析，语义一致性仍需要测试、`spec-reviewer` 与代码 review。
- 缺口段落内的引用被跳过，因此作者应确保缺口段落不被用来隐藏必要的可解析追溯引用。
- 实现事实集中在 Implementation Evidence 层，规范正文的 diff 更稳定；代价是跨层阅读时需要同时查看 `docs/IMPLEMENTATION_EVIDENCE.md`、测试与 gate 输出。
- `docs/spec/README.md` 与各规范文档需要保持一致；新增规范文件必须更新索引。

## Alternatives considered

- **继续使用行内证据标签或段落级 baseline**：否决；标签与哈希 baseline 增加维护面，且不能表达语义证明。
- **在规范正文直接写入“当前实现如何”的事实段落**：否决；实现演进会使规范正文过期，并诱导用实现现状替代规范修订。
- **只依赖人工评审、不运行 anchor checker**：否决；代码引用会在重构后静默失效，且无法机械阻断缺失引用。
- **把全部实现证据复制到规范文档**：否决；产生双份真源与同步负担，违反实现证据不是第二真源的原则。

## References

- `docs/spec/README.md`
- `docs/ARCHITECTURE.md` §4.2
- `docs/IMPLEMENTATION_EVIDENCE.md`
- `docs/VERIFICATION.md`
- `docs/adr/README.md`
- `docs/adr/0001-truth-source-and-conformance-model.md`
