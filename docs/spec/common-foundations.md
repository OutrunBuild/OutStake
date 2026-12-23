# Common Foundations

## 目标

本文档只记录当前规范中会持续影响上层语义的基础层规则：

- `src/libraries/TokenHelper.sol`
- vendored OpenZeppelin `ReentrancyGuardTransient.sol`（EIP-1153 transient 重入保护，经 `TokenHelper.sol` 继承；外部依赖，上游语义不记为本地保证）
- `src/libraries/SYUtils.sol`
- `src/libraries/AaveAdapterLib.sol`
- `src/libraries/WadRayMath.sol`
- `src/libraries/AutoIncrementIdUpgradeable.sol`
- `src/libraries/ArrayLib.sol`（地址数组构造辅助，语义权重低，本文档只列名）
- `src/libraries/GenesisGateLib.sol`
- `src/assets/base/OutrunERC20Upgradeable.sol`
- `src/assets/base/OutrunERC20PausableUpgradeable.sol`
- `src/assets/base/OutrunUniversalAssetsUpgradeable.sol`
- `src/assets/omnichain/OutrunOFTUpgradeable.sol`
- `src/assets/omnichain/OutrunRateLimiterUpgradeable.sol`
- `src/assets/interfaces/IUniversalAssets.sol`
- `src/libraries/oracle/OutrunExchangeOracleAdapter.sol`
- `test/upgradeable/SYUpgradeable.t.sol`
- `test/upgradeable/SYAdaptersUpgradeable.t.sol`
- `test/upgradeable/OracleSetterUpgradeable.t.sol`
- `test/upgradeable/OutrunUniversalAssetsUpgradeable.t.sol`

## 基础规则

- `address(0)` 作为 `NATIVE`
- `nonReentrant` 由 transient guard 提供
- `1e18` 是统一换算基准
- oracle-backed upgradeable adapters 通过 `exchangeRateOracle` storage 读取外部汇率
- `OutrunExchangeOracleAdapter` 的完整校验语义（raw answer 正性、`maxStaleness` 新鲜度窗口、可选 L2 sequencer 校验、归一化后非零校验、构造期 fail-fast 与裸算术 panic 边界、具名错误全集（5 个））以 `docs/spec/yield/oracles-and-integrations.md`「边界」为语义真源，本表不重复
- `uAsset` minter 债务由 `amountInMinted` 记录；`revokeMinter(minter)` 通过把 `mintingCap` 置零禁止后续 mint，但保留既有 `amountInMinted` 直到偿还
- `MintingStatus`（`mintingCap`/`amountInMinted`）以 uint128×uint128 打包持久化于单一 storage value slot（ERC-7201 命名空间 `outrun.storage.OutrunUniversalAssets`；按声明序 `mintingCap` 占低 128 位、`amountInMinted` 占高 128 位）；raw-slot 布局由 `test/upgradeable/OutrunUniversalAssetsStorageLayout.t.sol` 以原始槽位固化，字段顺序/宽度冻结，升级后任何重排/增删/缩放将静默错读 minter 债务台账；两字段共槽，`OutrunUniversalAssetsUpgradeable.sol::mint`/`OutrunUniversalAssetsUpgradeable.sol::checkMintableAmount` 等共读路径可在一次 SLOAD 内读完两字段
- `OutrunUniversalAssetsUpgradeable.sol::setMintingCap` 可把 `mintingCap` 下调至低于既有 `amountInMinted`：此后 `OutrunUniversalAssetsUpgradeable.sol::mint` 的前置 cap 校验失败、revert `ReachMintCap`，直到 `OutrunUniversalAssetsUpgradeable.sol::repay` 把 `amountInMinted` 冲减至新 cap 以下方自愈——属预期自愈语义，非故障；cap 置零时 repay 不产生自愈，mint 持续被阻断直至重新调升 cap（同 `revokeMinter`）
- `transferMinterDebt(from, to, amount)` 当前已实现为 owner-only 操作：要求 `from`、`to` 均非零、彼此不同、`amount` 非零；仅在两个 minter 地址之间迁移未偿债务，不 mint、不 burn、不 transfer，也不改变 `totalSupply` 或任一账户 `balance`
- `transferMinterDebt` 执行时减少 `from.amountInMinted`、增加 `to.amountInMinted`，并要求来源 minter 具备足额未偿债务、目标 minter 具备足够 `mintingCap` headroom；用途限定为修复无仓位债支撑的错账，不用于用户债务豁免、不用于活账本迁移
- `transferMinterDebt` 只迁移 `uAsset` 的 minter 级债务；若该 minter 还受 position 等模块账本约束，该债务已有真实仓位支撑，对它调用即打破镜像，`uAsset` 本身不会同步更新 position 台账（SP 侧亦无账本导出/导入入口）。跨账本不变量：`uAsset.mintingStatusTable[SP].amountInMinted == Σ positions[id].principalDebt`（应计利息单列不进铸账），仅由代码路径隐式维持，无链上强制；唯一可打破的是 `transferMinterDebt`，主网前 `owner` 需收敛为 timelock/multisig；用途限定同上条，活 SP 退役走清偿路径而非活账本迁移（三行对账式与验收步骤见 `docs/spec/position/accounting.md` §10.2）
- 储备铸烧路径：`OutrunUniversalAssetsUpgradeable.sol::setReserveMinter` 登记/撤销储备 minter（owner-only），`OutrunUniversalAssetsUpgradeable.sol::reserveMint`/`OutrunUniversalAssetsUpgradeable.sol::reserveBurn` 为储备背书铸/烧入口（仅已登记储备 minter 可调、`whenNotPaused`），不读/写 `mintingCap` 与 `amountInMinted`、不触碰 minter 债务台账，消费方为 PSM；完整语义见 `docs/spec/psm/peg-stability-module.md`
- `OutrunUniversalAssetsUpgradeable` 当前无 `sweep` 为有意设计：合约未继承 `TokenHelper` 且全继承链（`OutrunOFTUpgradeable`/`OutrunERC20PausableUpgradeable`/`OutrunERC20Upgradeable`/`OFTCoreUpgradeable`/`OutrunRateLimiterUpgradeable` 等自有及 LZ/OZ 上游基座）无救援入口，误转的 ERC20/NATIVE 余额不设 owner 救援路径；未来若新增 `sweep(address token,address to,uint256 amount)`，必须 `onlyOwner nonReentrant` 经 timelock/multisig，且在 `TokenHelper::_transferOut` 前对 `token == address(this)`（uAsset 自身）以同款式专属具名 error（如 `SweepInvalidToken`）阻断 revert；SY 与 NATIVE 不设阻断——uAsset 无 SY 绑定、无可比对的 SY 地址，亦无 native 计价/背书业务腿（native 仅经 OFT `send` 的 `msg.value` 消息费过手，经 `_payNative` 严格等额校验，沉淀仅发生在 endpoint 退款退至指向本合约的 `_refundAddress` 时，沉淀即属可救援余额），第三方 ERC20/NATIVE 余额与 uAsset 台账零耦合、属可救援对象；仓内 sweep 约定为 `SYBaseUpgradeable.sol::sweep` 与 `OutrunRouter.sol::sweep` 均不阻断 NATIVE（经 `TokenHelper::_transferOut` 以 NATIVE sentinel 转出），SY 侧阻断面仅 `yieldBearingToken()`（份额背书）与 `address(this)`（待烧份额），uAsset 侧无对应物、仅保留 `token == address(this)` 阻断。transfer 式 sweep 只移动 ERC20/NATIVE 余额，对 `totalSupply`、minter 债务台账（`mintingStatusTable`）与 position 台账（他合约存储）三者零接触；阻断 `token == address(this)` 的依据是 sweep uAsset 自身将使 owner 绕过 mint/cap 授权面获得流通代币，而非台账完整性。反向约束：不得为 rescue 回写 `amountInMinted`——该字段仅经 `OutrunUniversalAssetsUpgradeable.sol::mint`/`OutrunUniversalAssetsUpgradeable.sol::repay`/`OutrunUniversalAssetsUpgradeable.sol::transferMinterDebt` 变动，无仓位支撑的台账写入本身即是打破跨账本不变量 `uAsset.mintingStatusTable[SP].amountInMinted == Σ positions[id].principalDebt` 的方式（自愈对比见 `setMintingCap` 条目与 `OutrunUniversalAssetsUpgradeable.sol::transferMinterDebt` NatSpec，用途限定见 `transferMinterDebt` 条目）；uAsset 供给变动只可经合法入口（`mint`/`repay`、`reserveMint`/`reserveBurn`、OFT `_debit`/`_credit` 的 `_update` 流），绕过入口的铸/烧即造成供给与债务/储备背书的脱钩

### uAsset 错误与事件观测

- `OutrunUniversalAssetsUpgradeable.sol::setMintingCap` 与 `OutrunUniversalAssetsUpgradeable.sol::revokeMinter` 对零 minter 地址 revert `ZeroInput`；`OutrunUniversalAssetsUpgradeable.sol::mint` 对零 receiver 或零 amount、`OutrunUniversalAssetsUpgradeable.sol::repay` 对零 account 或零 amount revert `ZeroInput`
- `OutrunUniversalAssetsUpgradeable.sol::mint` 在本次铸出超过 minter 的 `mintingCap` headroom 时 revert `ReachMintCap`；`OutrunUniversalAssetsUpgradeable.sol::transferMinterDebt` 在目标 minter 无法容纳迁入债务时同样 revert `ReachMintCap`
- `OutrunUniversalAssetsUpgradeable.sol::setMintingCap` 在 `mintingCap` 超过持久化打包字段的域上限（`type(uint128).max`）时 revert `MintingCapTooLarge`；上限来自 `MintingStatus` 两字段的 uint128 打包布局，属 owner 配置面的 fail-fast 域守卫
- `OutrunUniversalAssetsUpgradeable.sol::repay`（来源为 `msg.sender` minter）或 `OutrunUniversalAssetsUpgradeable.sol::transferMinterDebt`（来源为 `from` minter）在销减量超过来源 minter 的未偿 `amountInMinted` 时 revert `ReachBurnCap`；该名称表示未偿债务余额不足，协议没有另一个可配置的独立 burn cap
- `OutrunUniversalAssetsUpgradeable.sol::transferMinterDebt` 对 `from`/`to` 任一为零地址、两者相同或 `amount == 0` revert `InvalidTransferParams`；`to` 为已登记储备 minter 时同样 revert `InvalidTransferParams`（储备路径不读债务台账，迁入即死账）
- `OutrunUniversalAssetsUpgradeable.sol::reserveMint` 与 `OutrunUniversalAssetsUpgradeable.sol::reserveBurn` 对未登记储备 minter 的 caller revert `NotReserveMinter`；`OutrunUniversalAssetsUpgradeable.sol::setReserveMinter` 对零 minter 地址、`OutrunUniversalAssetsUpgradeable.sol::reserveMint` 对零 receiver 或零 amount、`OutrunUniversalAssetsUpgradeable.sol::reserveBurn` 对零 account 或零 amount revert `ZeroInput`；两铸烧入口在 uAsset 暂停期经 `whenNotPaused` revert（fail-closed）
- `OutrunUniversalAssetsUpgradeable.sol::_authorizeUpgrade` 在新实现 `endpoint / decimalConversionRate / localDecimals` 与当前值不一致时 revert `InvalidOFTUpgradeConfig`；该校验仅对如实报告其构造期配置的实现生效（诚实实现一致性约束），恶意实现可伪造同 selector 返回值绕过，不替代 owner 对实现代码的审查
- 债务台账口径的五个 uAsset 事件及字段为：`MintUAsset(indexed minter, indexed receiver, amount)`、`BurnUAsset(indexed minter, amount)`、`SetMintingCap(indexed minter, oldMintingCap, newMintingCap)`、`RevokeMinter(indexed minter, oldMintingCap)`、`TransferMinterDebt(indexed from, indexed to, amount)`（声明见 `IUniversalAssets.sol`）
- `OutrunUniversalAssetsUpgradeable.sol::mint` 与 `OutrunUniversalAssetsUpgradeable.sol::repay` 分别伴随 `MintUAsset`/`BurnUAsset` 以及 ERC20 `Transfer`（铸出为零地址到 receiver，偿还为 account 到零地址）；`setMintingCap`、`revokeMinter`、`transferMinterDebt` 只改 minter 账本并发出各自 accounting event，不改变账户 `balance` 或 `totalSupply`，也不发出 ERC20 `Transfer`/`Approval`
- 储备铸烧路径三个 uAsset 事件及字段为：`SetReserveMinter(address indexed minter, bool status)`、`ReserveMintUAsset(address indexed minter, address indexed receiver, uint256 amount)`、`ReserveBurnUAsset(address indexed minter, uint256 amount)`（声明见 `IUniversalAssets.sol`）；`OutrunUniversalAssetsUpgradeable.sol::setReserveMinter` 由 owner 登记/撤销储备 minter 时发出 `SetReserveMinter`，`OutrunUniversalAssetsUpgradeable.sol::reserveMint`/`OutrunUniversalAssetsUpgradeable.sol::reserveBurn` 铸/烧成功时发出 `ReserveMintUAsset`/`ReserveBurnUAsset` 并伴随 ERC20 `Transfer`（铸出为零地址到 receiver，销毁为 account 到零地址）；三者均不改 `mintingStatusTable`，也不发 `MintUAsset`/`BurnUAsset`
- `OutrunOFTUpgradeable.sol::_debit` 与 `OutrunOFTUpgradeable.sol::_credit` 仅通过 ERC20 `_update` 产生 ERC20 `Transfer`：不读写 minter debt ledger，不改变 `amountInMinted`/`mintingCap`，也不发出 `MintUAsset`/`BurnUAsset`

- TokenHelper 资金转移契约：native 转出走低层 call，失败必须 revert `NativeTransferFailed`（不静默吞失败）；`_transferOut`/`_transferFrom` 零金额跳过不发起转账；`_transferIn`：native 分支自身不发起转账（资金随 `msg.value` 到达）、仅校验 `msg.value == amount`，ERC20 分支要求 `msg.value == 0` 且金额非零才执行 `safeTransferFrom`，两分支的 `msg.value` 校验均不因零金额跳过
- `TokenHelper.sol::_selfBalance`：token 为 NATIVE 哨兵时读 `address(this).balance`，否则读 `balanceOf(address(this))`；`OutrunSlisBNBSYUpgradeable` 用它在外部质押存款调用（Lista StakeManager `deposit()`，效果为 mint slisBNB）前后做余额差量计量
- `TokenHelper.sol::_safeApprove`：向目标 token 透传 `forceApprove`（USDT 类非标 approve 兼容）；消费方有三：`OutrunRouter.sol::_approveExact` 的定额 approval（拒绝 `type(uint256).max`、NATIVE 跳过）、SY 适配器的定额 approval（`OutrunL2StakedUsdsSYUpgradeable.sol::_redeem` 的 PSM3 swap 腿、`OutrunL2StakedUsdsSYUpgradeable.sol::_deposit` 的 PSM3 swap 腿，以及其余六族 `_deposit` 外部拉款腿（`OutrunWstETHSYUpgradeable`/`OutrunStakedUSDeSYUpgradeable`/`OutrunStakedUsdsSYUpgradeable`/`OutrunAaveV3SYUpgradeable`/`OutrunAsBNBSYUpgradeable`/`OutrunWeETHSYUpgradeable`），以同 call 消费额为界、外部协议按接口契约足额拉取时调用返回后残余 allowance 为 0），以及 `OutrunStakingPositionUpgradeable.sol::stakeForGenesis` 的 genesis launcher uAsset 定额 approval（授权额＝铸出额，返回后残余 allowance 由 `GenesisUAssetNotConsumed` 后置断言强制为 0）

## 单位模型

本节定义 mixed-decimals 双段换算语义，按当前实现直接描述。

- `exchangeRate` 的单位是 `canonical asset per 1 SY`，并按 `1e18` 缩放
- `SYBaseUpgradeable.sol::__SYBase_init` 将 SY 的 decimals 绑定为对应 yield-bearing token 的 decimals；跨 adapter 的 SY 份额单位以该绑定为准
- `SYBaseUpgradeable.sol::deposit` 将 `SYBaseUpgradeable.sol::_deposit` 返回的份额数量直接作为 `_mint` 数量，不对该返回值按 `exchangeRate` 二次换算；因此 1 SY unit 等于对应 yield-bearing-token domain 的 1 unit
- Aave 族的 yield-bearing-token domain 是 `scaledBalanceOf` 使用的 scaled-share domain，而非随流动性指数增长的 nominal balance domain；其存取与份额证据按 scaled-share unit 解释
- `canonicalAssetDecimals = SY.assetInfo().assetDecimals`
- `uAssetDecimals = uAsset.decimals()`
- `syAmount` 表示 `SY` 数量
- `canonicalAssetValue` 表示 canonical asset 单位下的价值
- `uAssetDebtUnits` 表示 `uAsset` decimals 口径下的债务单位
- 代码侧标识符对应：抵押定价在 `OutrunStakingPositionUpgradeable.sol::stakeForGenesis` 经 `_syToAsset` 内联换算完成（`SY -> canonical asset -> uAsset` 两段 down 得 collateralValue，v1 铸出量 = `collateralValue`（面值/价值平价，无缩放段）），落位为现行标识符——storage 债务域 `principalDebt`（写入新仓初始本金）、调用级 `mintedUAsset`（`Stake` 事件字段；`stakeForGenesis` 返回 positionId）；纯数值换算 helper 的通用形参（如 `_scaleCanonicalAssetToUAsset` 的 `amount`）不受此约束。uAsset 域数量的标识符一律携带显式 uAsset 标记；该规则约束代码标识符与文档中反引号标记的标识符，规则针对**语义命名层**的债务/价值量标识符：storage 债务域用 `principalDebt`（铸账本金，`Position` 字段/`positions()` 返回）与 `accruedInterest`（已结算利息），原 18-dec 点值参数族（`mintLtv`/`liquidationLtv`/`liquidationPremium`/`genesisRateMultiplier`）随 v1 无 LTV/无清算/零折扣决策整体删除，`duty`/`rate` 为 RAY 1e27 域（`1e27`=零费哨兵，v1 默认合法，`duty()` 视图）；调用级铸出量域用 `mintedUAsset`（`Stake` 事件字段），与 storage 债务域刻意异名；销债域拆两腿命名 `principalBurned`（本金腿，`redeem`）与 `interestPaid`（利息腿，`redeem`），属调用级销毁/转移量、不属铸出量域；preview 族返回值保留 `UAssetMintable` 命名——`-able` 后缀区分「可铸出量报价」与实际铸出量 `mintedUAsset`，属刻意的 quote/actual 命名区分；`_scaleCanonicalAssetToUAsset` 的 `amount` 等纯机械换算用途的短名，不视为域语义标识符，不受标记规则约束；不复用指 SY 本金的通名（如裸 `principal`）——uAsset 债务本金域用 `principalDebt`、SY 本金域用 `syStaked`，两域异名可辨，不约束中文散文里的『本金（principal）』一词

记：

- `roundDownDiv(x, y) = floor(x / y)`
- `roundUpDiv(x, y) = ceil(x / y) = floor((x + y - 1) / y)`

四个基础换算公式：

- `SY -> canonical asset`
  - down: `canonicalAssetValue = roundDownDiv(syAmount * exchangeRate, 1e18)`
- `canonical asset -> uAsset`
  - 若 `uAssetDecimals >= canonicalAssetDecimals`，`uAssetDebtUnits = canonicalAssetValue * 10 ** (uAssetDecimals - canonicalAssetDecimals)`
  - 若 `uAssetDecimals < canonicalAssetDecimals`，down: `uAssetDebtUnits = roundDownDiv(canonicalAssetValue, 10 ** (canonicalAssetDecimals - uAssetDecimals))`
- `uAsset -> canonical asset`
  - 若 `canonicalAssetDecimals >= uAssetDecimals`，`canonicalAssetValue = uAssetDebtUnits * 10 ** (canonicalAssetDecimals - uAssetDecimals)`
  - 若 `canonicalAssetDecimals < uAssetDecimals`，down: `canonicalAssetValue = roundDownDiv(uAssetDebtUnits, 10 ** (uAssetDecimals - canonicalAssetDecimals))`
  - 若 `canonicalAssetDecimals < uAssetDecimals`，up: `canonicalAssetValue = roundUpDiv(uAssetDebtUnits, 10 ** (uAssetDecimals - canonicalAssetDecimals))`
- `canonical asset -> SY`
  - down: `syAmount = roundDownDiv(canonicalAssetValue * 1e18, exchangeRate)`
  - up: `syAmount = roundUpDiv(canonicalAssetValue * 1e18, exchangeRate)`

### mixed-decimals up/up 双段复合取整偏差

- 当 `canonicalAssetDecimals < uAssetDecimals`（记 `f = 10 ** (uAssetDecimals - canonicalAssetDecimals)`）且 uAsset 数量 a 非 f 整除时，「`uAsset -> canonical asset` 用 up」与「`canonical asset -> SY` 用 up」的逐段复合（内层为调用点 up 模式换算、外层为 `canonical asset -> SY` 用 up 的内联公式 `roundUpDiv(canonicalAssetValue * 1e18, exchangeRate)`（非库成员，见上式））为 `roundUpDiv(roundUpDiv(a, f) * 1e18, exchangeRate)`，超出单次整体取整理想值 `roundUpDiv(a * 1e18, f * exchangeRate)` 至多 `1e18 / exchangeRate + 1` SY wei（exchangeRate ≥ 1e18 时 1 wei）
- 债务 f 整除性的破坏来源：partial redeem 的两腿 ceil 销债（本金腿 `principalBurned = ceil(principalDebt × syRedeemed / syStaked)`、利息腿 ceil 同式）；原 wrap redeem 任意整数减债与 keeper partial 赎回两个破坏来源已随 wrap/keeper 路径删除；v1 清算路径删除后 SP 侧 `_assetToSy`（`SYUtils.assetToSy` 的唯一 SP 消费链，经 `_liquidationSplit`）随之删除——`canonical asset -> SY` 的 down/up 仅为本文内联公式（见上），在 SP 侧均已无消费方；`SYUtils` 库内仅保留 `SYUtils.syToAsset`（down）单向换算
- 该偏差是 up/up 复合自身的方向性属性：复合值恒不低于精确面值，只可能多取、不会少取——对以 up 为保守方向的调用场景，只可能误拒、不会放行不足额
- 若债务 f 整除或 `uAssetDecimals <= canonicalAssetDecimals`，内层换算为精确乘法/no-op，复合结果与单层整体取整逐点相等

### ray 域换算（Aave 流动性指数）

ray（`1e27`）是 Aave 流动性指数的数值域，区别于上文 SYUtils 公式的 `1e18` canonical 域；两族换算函数各自独立、不得互相代用（ray 域换算对见下文，SYUtils 1e18 域公式见上文）。adapter 层 `OutrunAaveV3SYUpgradeable.sol::exchangeRate` 由 1e27 域指数 ÷ 1e9 派生 1e18 域汇率，属单位重标定而非函数族混用，见 `docs/spec/yield/yield-adapters.md` 的 `OutrunAaveV3SYUpgradeable` 行。

成对换算函数与舍入方向：

- `AaveAdapterLib.sol::calcSharesFromAssetHalfUp(amountAssets, index)`：内部走 `WadRayMath.rayDiv`，half-up 舍入；存款收份额方向——`OutrunAaveV3SYUpgradeable` 在 aToken 直存路径与 `_previewDeposit` 的 aToken 分支中以它把资产额折成 scaled shares；index==0 前置 revert `ZeroIndex()`——零指数意味着 Aave 储备未初始化或坏状态，三函数对该输入统一以具名错误 fail-closed，下两条同款守卫
- `AaveAdapterLib.sol::calcSharesFromAssetDown(amountAssets, index)`：`(amountAssets * 1e27) / index`，floor 舍入；存款收份额保守预览方向——`OutrunAaveV3SYUpgradeable` 在 `_previewDeposit` 的 underlying 分支中以它报价，同块满足 `preview ≤ execution`（执行侧 half-up，经 `scaledBalanceOf` 差量，最大 1 wei 低估、0 wei 高估，详见 `OutrunAaveV3SYUpgradeable.sol::_previewDeposit`），跨块见 `docs/spec/yield/yield-adapters.md` 预览注记；index==0 前置 revert `ZeroIndex()`（三函数统一具名守卫）；乘法 `amountAssets * 1e27` 为 checked，`amountAssets > type(uint256).max / 1e27`（≈1.1579e50）时溢出 revert Panic(0x11) fail-closed——Aave 资产域不可达（健康/已初始化的 Aave 储备 index 恒 ≥1e27 且金额远低于该阈值），属与下文 rayDiv `a` 超上界 guard 同类的完备性记录，运行期不触发
- `AaveAdapterLib.sol::calcSharesToAssetDown(amountShares, index)`：`(amountShares * index) / 1e27`，floor 舍入；赎回付资产方向——`OutrunAaveV3SYUpgradeable` 在 `_redeem` 与 `_previewRedeem` 中以它把 scaled shares 折回资产额；乘法 `amountShares * index` 同为 checked，`amountShares > type(uint256).max / index`（index ≥1e27 时至多 ≈1.1579e50，阈值随 index 增大递减）时溢出 revert Panic(0x11) fail-closed——不可达；index==0 前置 revert `ZeroIndex()`（三函数统一具名守卫，原静默返回 0 的 fail-silent 分支已收敛为具名 revert）

舍入对照：`calcSharesFromAssetHalfUp` 的 half-up 不是 `canonical asset -> SY` up 内联公式的恒向上语义——后者无条件向 ceiling 进位，前者仅在商的小数部分达到 0.5 及以上时进位；两者是不同数值域上的不同舍入策略，`AaveAdapterLib` 的 NatSpec 显式区分这一点以防混淆。

`WadRayMath.sol::rayDiv` 的 half-up 定义与溢出 guard 契约：

- half-up 定义：`c = (a * 1e27 + b / 2) / b`（余数加半除数后整除）
- `b == 0` revert — 空数据 `revert(0,0)`（汇编 `revert(0,0)`）为镜像 Aave gas 优化原文的刻意保留，属本仓 custom-error 可观测性约定的已记录例外；已在调用方 `AaveAdapterLib.sol::calcSharesFromAssetHalfUp` 前置 `if (index == 0) revert ZeroIndex()` 守卫（rayDiv 的生产调用方仅此一处，另两个不走 rayDiv 的换算函数在各自入口同款前置，三函数统一零指数具名守卫），index==0 为具名 selector 可观测
- `a` 超上界 revert：要求 `a <= (type(uint256).max - b / 2) / 1e27`（同为空数据 `revert(0,0)`；该分支阈值 `(max - b/2)/1e27 ≈1.1579e50` 远高于任何合理 `a`，仅为完备守卫）

`WadRayMath` 为镜像 Aave 上游 `WadRayMath` 语义的本仓库裁剪版（含空 `revert(0,0)` 的保留）；本节只记本仓库消费方向的契约，上游规则全集仍属外部依赖（体例同 `docs/spec/yield/oracles-and-integrations.md` 的 Evidence Rules：外部协议语义不得记为本地保证）。

## AutoIncrementId id 不变量

- `AutoIncrementIdUpgradeable` 的 counter 存于 ERC-7201 命名空间 slot（`outrun.storage.AutoIncrementId`），空槽初值 0，无初始化状态：`AutoIncrementIdUpgradeable.sol::__AutoIncrementId_init` 为空体占位（形态同 OpenZeppelin `ContextUpgradeable`），链入 init 链不写任何状态
- `AutoIncrementIdUpgradeable.sol::_nextId` 为 pre-increment：先自增再返回，首个签发 id = 1，严格单调递增，id 永不重用（自增用 `unchecked`，uint256 counter 溢出视为实际不可能）
- 消费面：`OutrunStakingPositionUpgradeable` 以 `_nextId()` 作为 positionId 来源

## Pause 与跨链 OFT 执行边界

`OutrunERC20PausableUpgradeable` 的 pause 语义用于阻断用户主动发起的本地 ERC20 transfer、mint、burn 业务入口，也阻断 pause 之后用户在源链新发起的 OFT outbound send。三 pause 开关 (SP / SY / uAsset) 任一关闭即冻结 SP 全部用户面（`stakeForGenesis` / `redeem`），uAsset 暂停为全协议熔断但 `_credit` 仍增供给，暂停矩阵见 `docs/spec/position/state-machines.md` §8.4。

`OutrunOFTUpgradeable` 的 LayerZero inbound `_credit` 执行路径是跨链消息生命周期的一部分，不能因为目标链本地 pause 阻断已经进入跨链流程的代币。因此，`_credit` 直接走基础 ERC20 `_update`，不经过 `OutrunERC20PausableUpgradeable._update whenNotPaused` (暂停期 `totalSupply` 单边增长需告警，`test/upgradeable/OutrunOFTUpgradeable.t.sol::testPausedTokenAllowsInboundCredit` 回归)。

该规则只豁免 inbound `_credit`，不扩大到用户主动发起的 outbound send、普通用户 transfer、`uAsset.mint`、`SY.deposit` 或 `SY.redeem`。`approve` 不受暂停影响 (OZ 标准，暂停期可预授权，见 `OutrunERC20PausableUpgradeable` 与本节)。

## OFT 与 minter 债务豁免边界

OFT outbound `_debit` burn 与 inbound `_credit` mint 均不触碰 minter 债务台账——不读/写任何 minter 的 `amountInMinted` 或 `mintingCap`，为设计语义。`_credit` 对零地址收款人重映射为 `0xdead`。

第二条豁免路径为 PSM 储备铸烧：`OutrunUniversalAssetsUpgradeable.sol::reserveMint` 与 `OutrunUniversalAssetsUpgradeable.sol::reserveBurn` 同样不读/写任何 minter 的 `amountInMinted` 或 `mintingCap`（储备 minter 的 `mintingStatusTable` 记录保持全零），为储备背书铸/烧的设计语义。两条豁免路径的 kill switch 各自独立：OFT 跨链侧是 LayerZero endpoint/DVN/peer 信任根（见「OFT 信任根与入站不限流/暂停豁免边界」），储备铸烧侧是 owner 调 `OutrunUniversalAssetsUpgradeable.sol::setReserveMinter(minter, false)` 撤销登记；`revokeMinter` 与 `setMintingCap` 置零只作用于债务台账口径，不影响储备路径。完整语义见 `docs/spec/psm/peg-stability-module.md`。

## OFT 与 rate limiter

`OutrunOFTUpgradeable` 继承 `OutrunRateLimiterUpgradeable`，对每个远程链的 outbound send 施加风控限额（部署不配置本地链限额）：

- 单位约定：`OutrunRateLimiterUpgradeable.sol::RateLimit` 的 `limit` / `amountInFlight`、`OutrunRateLimiterUpgradeable.sol::RateLimitConfig` 的 `limit` 与 `OutrunRateLimiterUpgradeable.sol::_amountCanBeSent` 返回的 `amountCanBeSent` 均在 LD（local decimals）域，与 `OutrunOFTUpgradeable.sol::_debit` 传入 `OutrunRateLimiterUpgradeable.sol::_outflow` 的 `amountSentLD` 同单位；`OutrunOFTUpgradeable.sol::setOutboundRateLimit` 的 `limit` 形参与部署脚本 env `*_OUTBOUND_RATE_LIMIT` 均按 LD 解释。18-dec 部署（DCR = 1e12）下 1 token = 1e18 LD，配置限额用 LD 全值（如 1000000e18），切勿按 SD（shared decimals，6 位）习惯填写——`1e12`（= 1 个 SD 单位 = dust 阈值）会被当作 LD 使用，任何真实出站立即 `RateLimitExceeded`
- outbound send 受 rate limit 约束：`_debit` burn 前先走 `_outflow` 记账，超过可用额度即 revert `RateLimitExceeded`
- 零金额/纯 dust 拒绝：`_debit` 对去 dust 后 `amountSentLD == 0`（含 `amountLD == 0` 与 `amountLD < decimalConversionRate`）revert `AmountTooSmall`，不进入 `_outflow`，因此不会刷新 `lastUpdated`；`_minAmountLD > 0` 时 dust/零额先触发 `SlippageExceeded`（`_debitView` 先行，`AmountTooSmall` 仅在 `_minAmountLD == 0` 时可见），两分支均不进 `_outflow`/不刷 `lastUpdated`/原子回滚；`quoteOFT().maxAmountLD` 受 rate limit 封顶而 `minAmountLD` 为 `decimalConversionRate`（dust 不可发送）
- 线性衰减回补模型：`decay = limit × timeSinceLastUpdate / window`；当前 in-flight = `max(0, 上次 in-flight − decay)`；可用额度 = `limit − 当前 in-flight`（距上次记账超过 `window` 后全量回补）；整数除法丢弃余数，`limit` 略大于 `window` 时仍呈阶梯回补（例 `limit=100000, window=86400` 时 `1s` 内 `decay=1`，余数丢弃；`limit=100, window=86400` 的长冻结例因下条配置期拒绝而不可配置），配置时必须满足 `limit ≥ window`（LayerZero 上游同款建议，见 `OutrunRateLimiterUpgradeable.sol::_amountCanBeSent` 与 `lib/layerzerolabs/devtools/packages/oapp-evm/contracts/oapp/utils/RateLimiter.sol::_amountCanBeSent`）以避免长时间“冻结”假象；`_checkAndUpdateRateLimit` 无论 `decay` 是否为 0 均将 `lastUpdated` 前移至当前块，时间余量不结转；`elapsed == window` 时 `decay == limit` 精确全量回满，短缺仅窗口内、单次 `< ceil(limit/window)`（阶梯精度说明，已借 `limit ≥ window` 约束收敛，见 `OutrunRateLimiterUpgradeable.sol::_amountCanBeSent` 与 `OutrunOFTUpgradeable.sol::setOutboundRateLimit`）
- `quoteOFT()` 的 `maxAmountLD` 受 rate limit 封顶：取 `min(amountCanBeSent, uint64.max × decimalConversionRate)` 再去 dust；`window == 0` 时不封顶
- `window == 0` 表示无限额，只存在于未配置/删除态：`setOutboundRateLimit` 拒绝 `window == 0`（revert `InvalidWindowSeconds`），`removeOutboundRateLimit` 删除配置后回到无限额；`removeOutboundRateLimit` 删除的是整条 `RateLimit` 记录（`amountInFlight`/`lastUpdated`/`limit`/`window` 一并清零），因此删除后再 `setOutboundRateLimit` 是从零会计、满额重新开始——与重配置 `setOutboundRateLimit` 的 checkpoint 保留 in-flight（见下条 checkpoint 语义）不同，remove 不可当作“暂停限流但保留会计”；该状态下基座 `OutrunRateLimiterUpgradeable.sol::getAmountCanBeSent` 返回无限额哨兵 `(0, type(uint256).max)`，OFT 层 override（`OutrunOFTUpgradeable.sol::getAmountCanBeSent`）返回 SD 域包络 `(0, uint64.max × decimalConversionRate)`
- 可观测性与误配区分：`window == 0` 的无限态在 `getAmountCanBeSent` 哨兵上不可区分有意无限与忘记配置，链上通过 `OutrunRateLimiterUpgradeable.sol::isRateLimited(dstEid)` 区分（`window != 0` 即已限流，`false` 即未配置/已删除）；部署与新增 peer、以及 `removeOutboundRateLimit` 后均需以该视图断言每个 live `dstEid` 为 `true`，监控 `OutboundRateLimitRemoved` 与新 `peers` 的无限态并阻断未限流时的 mint/bridge 入口，见 `docs/deployment.md## 跨链限流（OFT Outbound Rate Limit）高危参数校验清单` 清单
- checkpoint 语义：每次 `setOutboundRateLimit` 先以 0 记账结算当前 in-flight，再写入新限额；若限额被调低，已 in-flight 可瞬态超过新限额——此时可用额度为 0、outbound 暂时全部 revert，随衰减回补自愈
- `limit == 0` 且 `window > 0` 的永久全阻断态与 `0 < limit < window` 的粒度不足态均由 `limit < window` 以 `InvalidRateLimit` 在配置期拒绝：`OutrunOFTUpgradeable.sol::setOutboundRateLimit` 先拒绝 `window == 0`（revert `InvalidWindowSeconds`），再对 `limit < window`（覆盖 `limit == 0` 与 `0 < limit < window`）revert 同名 `InvalidRateLimit`，两者均不是运行期可达态（配置期 fail-fast）。暂停与限流为两级熔断，`limit==0` 单链冻结已由暂停替代，暂停矩阵见 `docs/spec/position/state-machines.md` §8.4。
- 部署约束：部署脚本对每个远程链强制设置限额与窗口，限额/窗口由 env 显式配置、无生产默认值，任一为 0 即部署 revert；该约束覆盖部署脚本与运行期 `setOutboundRateLimit` 双路径；部署测试断言值为 1_000_000 ether / 1h（测试断言值，非生产默认值）；该设置路径随 uAsset 部署调用（`OutstakeScript.s.sol::_deployUETH` / `_deployUUSD` / `_deployUBNB`）由 `BATCH=uasset` 批次分发启用
- 配置变更事件可观测性：`setOutboundRateLimit` 成功时同时发出两个事件——`OutrunRateLimiterUpgradeable.sol::_setRateLimits` 发出 `RateLimitsChanged(RateLimitConfig[] rateLimitConfigs)`，`OutrunOFTUpgradeable.sol::setOutboundRateLimit` 发出 `OutboundRateLimitSet(indexed eid, limit, window)`；`removeOutboundRateLimit` 成功时仅由 `OutrunOFTUpgradeable.sol::removeOutboundRateLimit` 发出 `OutboundRateLimitRemoved(indexed eid)`，不发 `RateLimitsChanged`。事件声明位于 `OutrunRateLimiterUpgradeable.sol` 与 `OutrunOFTUpgradeable.sol`
- 存储布局冻结：`OutrunRateLimiterUpgradeable.sol::RateLimit` 为 `OutrunRateLimiterUpgradeable.sol::OutrunRateLimiterStorage` 中 `rateLimits` 映射的持久化值，存于 ERC-7201 命名空间 `outrun.storage.OutrunRateLimiter`，两槽打包 `slot0 = amountInFlight:uint192|lastUpdated:uint64`、`slot1 = limit:uint192|window:uint64`，字段顺序/宽度/数量冻结，任何重排/增删/缩放将静默错读已持久化状态，见 `OutrunRateLimiterUpgradeable.sol::RateLimit`；`OutrunRateLimiterUpgradeable.sol::RateLimitConfig` 为内存态配置载体（`OutrunOFTUpgradeable.sol::setOutboundRateLimit` 构造、`RateLimitsChanged` 编码），不在该冻结范围内；布局由 `test/upgradeable/OutrunRateLimiterStorageLayout.t.sol` 以原始槽位固化，CI 阻断重排

## OFT 信任根与入站不限流/暂停豁免边界

`OutrunOFTUpgradeable.sol::_credit` 的入站铸币权完全委托给 LayerZero endpoint/DVN/peer 三元组——`OAppUpgradeable::lzReceive` 校验 `endpoint` 与 `peers` 后经 `OFTCoreUpgradeable::_lzReceive` 调 `OutrunOFTUpgradeable.sol::_credit` 直调 `OutrunERC20Upgradeable::_update` 铸造，不叠加链上二次签名/金额复核，遵循上游 `OFTCoreUpgradeable` 设计。该路径 bypass `OutrunERC20PausableUpgradeable::pause` 的 `whenNotPaused` 守卫，为跨链活性刻意豁免（暂停期已在途报文不可丢资产，见 `docs/spec/position/state-machines.md` §8.4 与 `test/upgradeable/OutrunOFTUpgradeable.t.sol::testPausedTokenAllowsInboundCredit`），但导致目标链单方 `pause()` 不阻断入站增发，`totalSupply` 可单边增长需告警。

- 信任根：endpoint 地址、DVN quorum、peer 映射三者即为伪造边界；任意一方被接管/误配即可按 `uint64` wire 包络（`OutrunOFTUpgradeable.sol::_maxOFTAmountLD` = `uint64.max × decimalConversionRate`）单消息任意 `_amountLD`、无限消息累积铸造，无链上 cap。
- 限流边界：`OutrunRateLimiterUpgradeable.sol::_outflow` 仅在 `OutrunOFTUpgradeable.sol::_debit` 出站 burn 前记账，`OutrunOFTUpgradeable.sol::_credit` 入站不经限流；`OutrunOFTUpgradeable.sol::getAmountCanBeSent`/`OutrunOFTUpgradeable.sol::quoteOFT` 的出站可用额度不约束入站。
- 债务豁免：`OutrunOFTUpgradeable.sol::_credit`/`OutrunOFTUpgradeable.sol::_debit` 均不读/写 minter `amountInMinted`/`mintingCap`（见 `## OFT 与 minter 债务豁免边界`），跨链不移动债务台账。
- 送达层假设·重放：入站重放防护完全外包给 LayerZero endpoint——`EndpointV2.sol::lzReceive` 先经 `MessagingChannel.sol::_clearPayload` 按 `(receiver, srcEid, sender, nonce)` 路径比对并删除已验 payloadHash（先删后执行，防执行期重入），再回调 receiver；重放已执行报文或以不同 payload 复用已验 nonce 均 revert `LZ_PayloadHashNotFound`，未验 nonce 不被执行（lazy 推进遇空槽 revert `LZ_InvalidNonce`）；OApp 侧仅 `OAppReceiverUpgradeable.sol::lzReceive` 的 `OnlyEndpoint`/`OnlyPeer` 两道校验，无本地 nonce 台账。上游语义，不记为本地保证。
- 送达层假设·乱序：`OutrunOFTUpgradeable` 继承链未 override `OAppReceiverUpgradeable.sol::nextNonce`，取上游默认返回 0——不要求按序投递，链下 executor 可乱序投递同一 path 上已验报文（endpoint 仍不跳过未验 nonce，见 `MessagingChannel.sol::_clearPayload` lazy 推进守卫）。安全前提：OFT send/credit 报文无状态且可交换——每条报文独立铸造自身金额，入站铸量与执行顺序无关；任何引入序依赖语义的跨链扩展（compose、批量、状态机同步）必须先 override `nextNonce` 并同步修订本节，否则乱序投递将破坏其顺序假设。
- 送达层假设·失败报文生命周期：OFT 为 burn-on-send（`OutrunOFTUpgradeable.sol::_debit` 源链发送即销毁），在途资产的唯一形态是跨链报文本身。目标链执行 revert 时 `EndpointV2.sol::lzReceive` 整体回滚、已验 payloadHash 留存，报文停留 verified-not-executed 态，任何人可携带原报文重调 `EndpointV2.sol::lzReceive` 重试；`EndpointV2.sol::clear`（OApp/delegate 授权）为放弃执行通道，对 OFT 等价 burn-without-mint（源链已烧、目标链永不铸，链上不可逆），与暂停期阻断 `_credit` 属同类永久损失；endpoint 另设报文治理通道 `MessagingChannel.sol::nilify`（暂停执行、待重验后恢复可执行）与 `MessagingChannel.sol::burn`（永久放弃，永不可执行/重验），均 OApp/delegate 授权。当前 `OutrunOFTUpgradeable.sol::_credit` 可达 revert 面近零（零地址收款人重映射 `0xdead`、直调 `OutrunERC20Upgradeable::_update`，见「Pause 与跨链 OFT 执行边界」），卡报文主因在基础设施层（executor gas/配置、DVN/endpoint 故障）；为 `_credit` 新增任何可达 revert 条件等价主动扩大卡报文面，须先按本节评估 endpoint 重试/放弃语义。
- 送达层假设·在途可观测性：`amountInFlight` 为时间衰减近似（仅按 `_debit` 出站记账与窗口衰减回补，不随对侧 `_credit` 实际入账回减），协议无逐消息在途对账表；卡报文（verified-not-executed）的链下观测手段是 `PacketVerified` 未伴随 `PacketDelivered` 的积压监控（排除已发 `PacketNilified`/`PacketBurnt` 终态的 nonce，二者不再发 `PacketDelivered`），处置 runbook 见 `docs/deployment.md## 跨链信任根投产校验与应急处置`。
- 运维收敛：部署校验、监控、应急见 `docs/deployment.md## 跨链信任根投产校验与应急处置`；本节为语义真值，`docs/deployment.md` 为操作真值。

## OFT 换算参数与发送/部署校验语义

`OutrunOFTUpgradeable` 继承 LayerZero `OFTCoreUpgradeable`，跨链金额在 LD（local decimals）与 SD（shared decimals）两域间换算：

- decimalConversionRate（DCR）= `10 ** (localDecimals − sharedDecimals)`，immutable；`sharedDecimals` 默认 6（Outrun 代码未覆盖），18-dec 部署下 DCR = 1e12
- `OutrunOFTUpgradeable.sol::constructor` 拒绝 `uint64.max × DCR` 无法容纳于 `uint256` 的 DCR，确保每个有效 SD 金额均可换算为 LD
- 发送金额经 `_removeDust` 去 dust（按 DCR 粒度截断低位）后 burn：实际 burn 与跨链到账金额均为去 dust 后金额（≤ 用户输入 `amountLD`；源/目标 localDecimals 相同时到账数值相等），dust 保留在发送方源链余额中、不被 burn、不跨链
- `_debitView` 在去 dust 后金额低于 `minAmountLD` 时 revert `SlippageExceeded`：`minAmountLD` 是发送方滑点保护下限
- LD→SD 换算结果超过 `uint64.max` 时 revert `AmountSDOverflowed`：单笔发送受 SD 域上限约束（对应 LD 上限 = `uint64.max × DCR`）
- `approvalRequired()` 返回 `false`；`token()` 返回 `address(this)`：OFT 合约本身不要求 allowance

部署与升级一致性约束（`OutrunUniversalAssetsUpgradeable`）：

- ERC20 `decimals()` 元数据与 OFT 换算参数 `localDecimals` 是同一真源：`OutrunOFTUpgradeable.sol::__OutrunOFT_init` 不接收独立 decimals 参数，ERC20 `decimals()` 直接取自构造期固化的 `OutrunOFTUpgradeable.sol::localDecimals()`（single source of truth）；标准部署路径（`OutrunUniversalAssetsUpgradeable.initialize` → `__OutrunOFT_init`）下不再暴露独立 decimals 形参，ERC20 `decimals()` 元数据由 `localDecimals()` 唯一派生，不存在与 localDecimals 不一致的部署路径
- `OutrunOFTUpgradeable.sol::constructor` 拒绝 `lzEndpoint == address(0)`，revert `InvalidLayerZeroEndpoint`；标准部署脚本的 `OutstakeScript.s.sol::_validateUAssetDeploymentConfig` 可能在 implementation 创建前以 `InvalidEndpoint` 预检同一输入；该预检的调用方（uAsset 部署调用）由 `BATCH=uasset` 批次分发启用
- `OutrunUniversalAssetsUpgradeable.sol::_authorizeUpgrade`（owner-only）比较新实现 getter 返回的 endpoint、decimalConversionRate、localDecimals 与当前值；对忠实报告其构造期配置的实现可拦截参数误配，但 getter 读数来自新实现自身，恶意实现仍可伪造相同 selector 返回值，故该校验只表达诚实实现的一致性约束，不替代 owner 对实现代码的信任与审查
- 实现 initializer lock：`OutrunOFTUpgradeable.sol::constructor` 调用 `_disableInitializers()`，故 implementation 本尊不可被直接 `initialize`（直接调用回退 `Initializable.InvalidInitialization`），只能经 `ERC1967Proxy` delegatecall 走 `OutrunUniversalAssetsUpgradeable.sol::initialize` 初始化；由 `test/upgradeable/OutrunUniversalAssetsUpgradeable.t.sol::testImplementationCannotBeInitializedDirectly` 锁定；`OutrunStakingPositionUpgradeable.sol::constructor` 与 `SYBaseUpgradeable.sol::constructor` 同样禁用 initializer

单笔发送的 SD 域 LD 上限 = `uint64.max × decimalConversionRate`；`quoteOFT().maxAmountLD` 为该值与 rate-limit 可用额度的 `min` 再去 dust（`window == 0` 时等于该值），见上文 `## OFT 与 rate limiter` 小节。

## 结论

当前上层产品语义仍然建立在：

1. 统一的 native/ERC20 资金契约
2. 统一的 allowance 语义
3. 统一的 transient reentrancy guard
4. 统一的 18-decimal 兑换规则
5. proxy-backed upgradeable deployment model
