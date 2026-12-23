# OutStake

Foundry-only workspace.

Project commands:

- `npm run lint`
- `npm run build`
- `npm run test`
- `npm run gas:report`

Harness commands:

- `npm run gate:fast` - rapid local feedback: fmt, lint, build, and changed/mapped tests
- `npm run gate` - default local gate, same as `gate:fast`
- `npm run gate:full` - release-like local gate
- `npm run gate:ci` - CI gate; CI runs the full gate over all surface files via `--all`

`script/harness/gate.sh --classify-only` emits policy-derived orchestration fields without running verification commands.

## How The Gate Works

1. **Classify surfaces** - every changed file is matched against `.harness/policy.json`.
2. **Classify change class** - Solidity diffs are parsed for semantic changes while ignoring comments, whitespace, and punctuation-only lines.
3. **Select orchestration** - gate emits `orchestration_profile`, `harness_writer_roles`, `code_writer_roles`, and `code_review_roles`.
4. **Run verification** - normal gate profiles run commands selected by profile and changed-file scope, plus the spec-anchor, ADR, and code-containment checkers on every verify.
5. **Emit run record** - when `RUN_RECORD_PATH` is set, the gate writes classification, orchestration, command results, and final verdict.

In verify mode the gate also runs the policy-enabled checkers on every verify (including no-op): `script/harness/check-spec-anchors.sh` over the Product Truth documents (no inline evidence labels; every `File.sol::symbol` reference in non-skipped paragraphs is validated; `current` means the anchor resolves, `stale` means unresolved but present in the version 2 baseline, `missing` means unresolved and unexempted), `script/harness/check-adr.sh` over the local-only, `.gitignore`d `docs/adr/` store (numbering, frontmatter, sections, supersession links, index, template, and no code references — `code_reference` rejects source/script/test paths, Solidity filenames, bare `.sh` / `.py` / `.js` / `.ts` script filenames, and code anchors in numbered ADRs; when `adr.local_only=true` and the directory is absent in clean clones/CI, the checker exits 0 with `skipped: true` and the gate emits `adr_status=skipped`), and `script/harness/check-code-containment.sh` over policy-matched Solidity files (no `docs/` paths or ADR identifiers in comments/NatSpec/error strings). The gate emits `spec_anchors_status`, `adr_status` (`pass` / `fail` / `skipped`), and `code_containment_status`; their failures are blocking when each checker's `hard_block_on_broken=true` and warnings otherwise. The gate also emits `adr_required` / `adr_changed` and blocks with `adr_required_missing` when a change matches policy `adr.required_paths` without a changed numbered ADR file — only when the local ADR store exists — and enforces the version 2 spec-anchor baseline growth guard with `spec_baseline_growth`.

Product Truth prose is normative by default; `check-spec-anchors.sh` checks traceability references mechanically while `spec-reviewer`, code review, and tests remain responsible for semantic conformance. Architecture decisions are recorded locally in the local-only `docs/adr/` store (gitignored, not committed/pushed or distributed with the repository) using `docs/adr/template.md` and indexed in `docs/adr/README.md`; ADRs are Decision-layer records, not specs, and must not reference code — only `docs/**` documents and other ADRs. Open-source Solidity code comments must be self-contained; they must not reference internal docs or ADR identifiers (see `docs/VERIFICATION.md` and `AGENTS.md`).

Change classes: `no-op` | `non-semantic` | `test-semantic` | `prod-semantic`.

Orchestration profiles:

| Profile | Meaning |
|---|---|
| `direct` | main session edits; no writer/reviewer dispatch |
| `direct-review` | main session edits; selected reviewers run |
| `delegated` | policy-selected writer handles docs/process/control changes |
| `full-review` | policy-selected writer plus full review matrix |
| `full-subagent` | full review plus independent verifier |
| `blocked` | stop before editing |
| `no-op` | no classified changes |

Production Solidity semantic changes never downgrade by static allowlist and never escalate by static keyword denylist alone. Small localized production Solidity changes may use `direct-review` only after a main-session Risk Analysis Record. If analysis is incomplete or uncertain, use at least `full-review`.

## Verification Commands

The per-command condition matrix (fast vs full/ci gating for fmt, lint, build, targeted/full tests, slither, shell/JS syntax, and npm ci) is maintained as a single source in `docs/VERIFICATION.md`.

## Test Mapping

When production Solidity changes, `gate:fast` resolves targeted tests from `policy.json -> test_mapping`. Each rule maps source paths to `change_tests` and `evidence_tests`.

Repository layout:

- `src/assets/{base,interfaces,omnichain}`
- `src/position/{interfaces}` plus `OutrunStakingPositionUpgradeable.sol`
- `src/psm/{interfaces}` plus `OutrunPSMUpgradeable.sol`
- `src/usr/{interfaces}` plus `OutrunUSRVaultUpgradeable.sol`
- `src/yield/{interfaces,adapters/{aave,aster,ethena,etherfi,lido,lista,sky}}` plus `SYBaseUpgradeable.sol`, `OutrunL2OracleBackedSYUpgradeable.sol`, `OutrunL2StakedTokenSYUpgradeable.sol`
- `src/router/{interfaces}` plus `OutrunRouter.sol`
- `src/integrations/{aave,aster,etherfi,lido,lista,sky}`
- `src/libraries/...`（明细见 `docs/ARCHITECTURE.md` §1.8 底层库，以文件树与 `.harness/policy.json` 为准）
- `test/{deploy,psm,support,upgradeable,usr}`
- `script/{deploy,deploy/deployment,harness,lib,ops}`
- `.harness/{runtime,schemas}` and `docs/`

## Integration Notes — Self-Issued Tokens: Weird-ERC20 Disclosure

Third-party integrators (DEXs, vaults, bridges, memeverse, or any external protocol) must not assume standard ERC20 behavior when integrating the self-issued token family: `uAsset` (`OutrunUniversalAssetsUpgradeable` / `OutrunOFTUpgradeable`) and SY shares (`SYBaseUpgradeable` family). The six behaviors below are intentional by design, documented as the product truth in `docs/spec/common-foundations.md`, but summarized here for external visibility so integrations do not rely on `totalSupply` or transfer-amount invariants that do not hold.

Integration entry points (genesis): new uAsset supply is handed to the Memeverse launcher through two gates; beyond them, the leveraged-genesis entry `OutrunRouter.sol::leveragedGenesisByPSM` pays the PSM-minted uAsset to the Memeverse-side POLend contract as leveraged-genesis interest (borrowed quota credited to `genesisUser`; no position, no launcher delivery; owner-registered `polend` target). Path A is the router-side PSM gate — `OutrunRouter.sol::genesisByPSM` (reserve token -> PSM 1:1 face-value mint of uAsset; no position, no debt; router-side full-consumption post-assertion). Path B is a physically gated value-parity genesis position: `OutrunStakingPositionUpgradeable.sol::stakeForGenesis` is the native SP entry — the position's minted uAsset is minted to the SP itself and atomically delivered to the launcher within the same transaction (exact approve + full-consumption post-assertion, `GenesisUAssetNotConsumed` rollback), with no discount or LTV-style scaling segment (collateral value passes SY -> canonical asset -> uAsset at parity). The router's `genesisByToken` / `genesisBySY` are thin-forwarding convenience entries (token -> SY swap leg kept on `genesisByToken`); any EOA or contract may call `SP.stakeForGenesis` directly — the router is not a required path (`mintSYFromToken` + a direct `stakeForGenesis` remains the equivalent two-step combination). Supply-side context: PSM (`OutrunPSMUpgradeable`) provides reserve-backed 1:1 mint/redeem per uAsset family, and USR (`OutrunUSRVaultUpgradeable`) provides ERC4626 savings vaults (suETH/suUSD/suBNB). The position layer no longer exposes keeper / harvest / wrap surfaces, and v1 has no liquidation path — positions are exited only via `OutrunStakingPositionUpgradeable.sol::redeem`. Cross-repo wiring constraints for Memeverse/POLend (18-decimals family rule, no-callback ERC20 semantics, pause linkage matrix, maxReserve checks, anchor-supply reconciliation) are specified in `docs/spec/protocol.md` (「跨仓库接线约束（Memeverse/POLend）」).

| # | Weird-ERC20 pattern | Carries | Location | Integrator impact / required handling |
|---|---|---|---|---|
| 1 | Pausable — `whenNotPaused` freezes all transfers/mints/burns (user-initiated `transfer`/`transferFrom`/`mint`/`repay`/`SY deposit`/`SY redeem`/OFT outbound `send`) | SY family, uAsset | `OutrunERC20PausableUpgradeable.sol::_update` (`whenNotPaused`); `SYBaseUpgradeable.sol::deposit` / `SYBaseUpgradeable.sol::redeem` (`whenNotPaused`); `docs/spec/common-foundations.md`「Pause 与跨链 OFT 执行边界」 | Owner circuit-breaker. Integrators must handle `transfer`/`redeem`/`send` reverts during pause and not treat `approve` as frozen — `approve` bypasses `_update` per OZ standard and remains usable while paused. |
| 2 | Upgradeable (UUPS proxy) | SY family, uAsset, `OutrunStakingPositionUpgradeable` | Each `*_Upgradeable.sol::_authorizeUpgrade` (e.g. `OutrunUniversalAssetsUpgradeable.sol::_authorizeUpgrade`, `SYBaseUpgradeable.sol::__SYBase_init`); `docs/spec/common-foundations.md`「部署与升级一致性约束」 | Single-sig owner upgrade with no timelock (trust assumption, see `docs/spec/common-foundations.md`). On-chain behavior can change; do not hardcode logic that assumes immutable bytecode. |
| 3 | OFT outbound dust truncation — actual bridged amount may be less than requested | uAsset | `OutrunOFTUpgradeable.sol::_debit` / `OutrunOFTUpgradeable.sol::_debitView` (dust check), `OutrunOFTUpgradeable.sol::_removeDust`; `docs/spec/common-foundations.md`「OFT 换算参数与发送/部署校验语义」 | Cross-chain amount is truncated to `DCR = 10**(localDecimals-sharedDecimals)` granularity: `amountSentLD = floor(amountLD / DCR) * DCR`. Dust (< DCR) stays in sender balance, never burned or bridged. Loss ≤ 1 SD unit per send (on 18-dec deployments DCR=1e12, i.e. < 1e-6 token). Call `quoteOFT()` / `quoteSend()` and enforce `minAmountLD = DCR`; do not assert `amountReceived == amountRequested`. |
| 4 | OFT `send` does not use ERC20 `allowance` | uAsset | `OutrunOFTUpgradeable.sol::approvalRequired` / `OutrunOFTUpgradeable.sol::token` (`approvalRequired() == false`, `token() == address(this)`); `docs/spec/common-foundations.md` OFT sections | LayerZero OFT native semantics. Integrators must not `approve` the OFT contract for `send`; no allowance is consumed. Standard ERC20 `transferFrom` allowance checks do not apply to the cross-chain path. |
| 5 | Inbound `_credit` mints while paused — `totalSupply` can increase during pause | uAsset | `OutrunOFTUpgradeable.sol::_credit` (calls `OutrunERC20Upgradeable._update` bypassing `whenNotPaused`, remaps zero-recipient to `0xdead`); `docs/spec/common-foundations.md`「Pause 与跨链 OFT 执行边界」, `docs/spec/protocol.md`「当前范围 · assets」 | Asymmetry is intentional for cross-chain safety: in-flight LayerZero messages must not revert or funds are permanently lost. Integrators must not assume `totalSupply` is static while `paused() == true`; monitor `Transfer` events from `address(0)` during pause. |
| 6 | Forced native reception (`receive()`) — contract balance can be inflated by anyone | SY family | `SYBaseUpgradeable.sol::receive` (`receive() external payable {}`) | Anyone can force-send native ETH/BNB to an SY contract via `selfdestruct` or coinbase. This does not mint SY shares and is not yield-bearing (`_selfBalance` aware). SY `sweep()` can rescue stranded native only by owner and blocks `yieldBearingToken` and `address(this)`. Do not account SY backing by `address(this).balance`. |

References: `docs/spec/**` is approved should-be truth (Product Truth): see `docs/spec/common-foundations.md` ("Pause 与跨链 OFT 执行边界", "OFT 与 minter 债务豁免边界", "OFT 换算参数") and `docs/spec/protocol.md` (system scope). Current code, tests, and deployment artifacts are Implementation Evidence; code comments at the cited locations are descriptive only.
