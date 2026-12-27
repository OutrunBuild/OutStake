# OutStake 架构总览

## 1. 模块地图

### 1.1 资产层

- `src/assets/base/OutrunERC20Upgradeable.sol`
- `src/assets/base/OutrunERC20PausableUpgradeable.sol`
- `src/assets/base/OutrunUniversalAssetsUpgradeable.sol`
- `src/assets/omnichain/OutrunOFTUpgradeable.sol`
- `src/assets/omnichain/OutrunRateLimiterUpgradeable.sol`（共享 OFT outbound rate-limit 抽象基类）
- `src/assets/interfaces/IUniversalAssets.sol`
- uAsset 统一债务与流通资产层，维护按 minter 维度的 mint cap / 已铸造债务 / mint / repay 路径，以及 PSM 消费的储备铸烧路径（`OutrunUniversalAssetsUpgradeable.sol::setReserveMinter` 登记、`::reserveMint` / `::reserveBurn` 铸烧，豁免 minter 债务台账），并继承 ERC20 / pause / OFT 跨链铸烧能力。
- state-bearing uAsset 使用 `Upgradeable` 后缀变体并通过 `ERC1967Proxy` + UUPS 部署。
- `OutrunUniversalAssetsUpgradeable` 直接继承 `UUPSUpgradeable`；其自定义 `OutrunOFTUpgradeable` 基于 LayerZero 官方 `OFTCoreUpgradeable` / `OAppUpgradeable` 路径，保留自定义 ERC20 metadata/decimals，不在需要自定义 metadata/decimals 时继承默认 `OFTUpgradeable`。

### 1.2 仓位层（v1 收益背书凭证层：genesis-only、面值铸造、0% 利率默认、无清算）

- `src/position/OutrunStakingPositionUpgradeable.sol`
- `src/position/interfaces/IOutrunStakeManager.sol`
- v1 产品定义：SP = **Memeverse 专用、按面值铸造、零利息、无清算的收益背书凭证层**。唯一铸造入口 `OutrunStakingPositionUpgradeable.sol::stakeForGenesis`（SP 原生物理门：铸出 uAsset 交易内全额交 SP 侧 `genesisLauncher`，后置断言强制全额消费）；自由借贷入口 `stake` 不存在。
- 面值铸造（价值平价）：`mintedUAsset = floor₂(syStaked × SY.exchangeRate())`（两段 down，无 LTV 缩放、无利率乘数）——背书不变式 `positions.principalDebt ≤ syStaked × exchangeRate(铸造时点)` 由取整方向构造成立。
- 计息为 duty 域 virtual accrual（`rate = rmul(rpow(duty, dt), rate)`，timestamp 锚定）；v1 全族默认 `duty = 1e27` 零费（`rate` 永不前移、债务冻结、背书率单调上升），`setDuty` 保留（接受域 `[1e27, DUTY_CAP]`）。
- 无清算：链上不设清算、LTV 或再融资机制；`OutrunStakingPositionUpgradeable.sol::redeem` 任意时刻按比例双腿销债（本金腿 burn 并冲销 minter 台账、利息腿转协议金库——v1 零费下恒 0）是唯一出清通道。
- **铸造侧率值链上守卫按族分形，oracle fail-closed 栈为 oracle-fed 族唯一链上防线**：v1 无 LTV/清算后，汇率虚高时面值铸造即超铸——oracle-fed 族由正性/round 完整性/新鲜度/sequencer/归一化非零校验 + SY 基类锚点偏差熔断守卫，Sky L2 族由 PSM3-SSR 双源偏差守卫守率值（`OutrunL2StakedUsdsSYUpgradeable.sol::exchangeRate`，偏离超 `maxDeviationBps` 即 revert `RateDeviationExceeded` fail-closed），另有族无关的 `ZeroExchangeRate` 单点守卫（关键级上调，语义真源 `docs/spec/yield/oracles-and-integrations.md`）。
- **`mintingCap` 为唯一供给刹车**：uAsset minter 台账的 cap 直接限总供给，原「背书保护」（LTV）职责并入；背书由价值平价铸造构造保证。风险按五层瀑布承接（见 §7 风险模型）。
- `OutrunStakingPositionUpgradeable` 作为 UUPS implementation 部署在 `ERC1967Proxy` 后；`SY`、`uAsset`、`protocolTreasury`（协议金库，利息腿接收方）等依赖由 initializer 写入 storage。
- 行为规格真源：`docs/spec/position/accounting.md`（账务、计息、背书不变式与错误/事件真源）、`docs/spec/position/state-machines.md`（状态机与暂停矩阵）。

### 1.3 PSM 层（锚定兑换供给路径，现状：单实例单储备已落地（三实例 + (uAsset, reserveToken) 配对绑定，UUSD 族仅设 USDC 储备腿））

- `src/psm/OutrunPSMUpgradeable.sol`
- `src/psm/interfaces/IPSM.sol`
- 每个 (uAsset, reserve) 配对一个实例（现状即单实例单储备，共三实例）：UUSD 仅设 USDC-PSM 单实例，UETH / UBNB 各一原生实例，共三实例，每实例绑定单一储备（UETH / UBNB 为 NATIVE 哨兵），以绑定储备与对应 uAsset 按固定 1:1 面值双向兑换（`OutrunPSMUpgradeable.sol::mint` / `::redeem`，只操作绑定储备），为 uAsset 提供独立于 CDP 的锚定供给来源。
- 铸 / 烧经 uAsset 储备铸烧路径（`reserveMint` / `reserveBurn`），豁免 minter 债务台账；兑换费率与 `stockCap` 口径以行为规格真源为准；PSM 自身不设 pause、无 owner 提取面——计费结余经无许可 `OutrunPSMUpgradeable.sol::sweepFees` 提取至 `feeRecipient`（部署期 initialize 绑定初值，运行期可经 owner-only `OutrunPSMUpgradeable.sol::setFeeRecipient` 变更）。
- 行为规格真源：`docs/spec/psm/peg-stability-module.md`。

### 1.4 USR 层（储蓄金库）

- `src/usr/OutrunUSRVaultUpgradeable.sol`
- `src/usr/interfaces/IUSRVault.sol`
- 每个 uAsset 族一个 ERC4626 vault 实例（suETH / suUSD / suBNB，share 即该族 suToken）：存入对应 uAsset、随存随取，share 价格按治理设定的族利率（`usrRate`，取值边界与默认值以行为规格真源为准）按秒增长（timestamp 锚定）。
- 硬预算 fail-safe：禁 mint 计息，owner 计息注资唯一入口是 `OutrunUSRVaultUpgradeable.sol::fund`，利息预算由余额超出份额负债的部分支撑；无 sweep、无回收函数，入池资金仅存款人可经 ERC4626 提款取出。
- USR vault 不是 uAsset 的 minter 或储备 minter，无需任何 uAsset 侧登记。
- 行为规格真源：`docs/spec/usr/usr-vaults.md`。

### 1.5 收益层

当前 yield adapter 路径以 `find src/yield -type f` 和 `.harness/policy.json` 分类为准；本节列出当前收益层 product adapter、共享 base 与 interface 源文件。

- `src/yield/SYBaseUpgradeable.sol`
- `src/yield/adapters/aave/OutrunAaveV3SYUpgradeable.sol`
- `src/yield/adapters/aster/OutrunAsBNBSYUpgradeable.sol`
- `src/yield/adapters/ethena/OutrunStakedUSDeSYUpgradeable.sol`
- `src/yield/adapters/etherfi/OutrunWeETHSYUpgradeable.sol`
- `src/yield/adapters/lista/OutrunSlisBNBSYUpgradeable.sol`
- `src/yield/adapters/lido/OutrunWstETHSYUpgradeable.sol`
- `src/yield/adapters/lido/OutrunL2WstETHSYUpgradeable.sol`
- `src/yield/adapters/sky/OutrunStakedUsdsSYUpgradeable.sol`
- `src/yield/adapters/sky/OutrunL2StakedUsdsSYUpgradeable.sol`
- `src/yield/OutrunL2StakedTokenSYUpgradeable.sol`
- `src/yield/OutrunL2OracleBackedSYUpgradeable.sol`（oracle-backed L2 SY 变体抽象基类）
- `src/yield/interfaces/IStandardizedYield.sol`
- SY 份额层抽象，把外部收益资产包装为统一的 deposit / redeem / preview / exchangeRate 接口。
- 所有当前 SY adapter product surface 都通过 `ERC1967Proxy` + UUPS 部署，包括 Lido 相关 adapter。`SYBaseUpgradeable` 统一继承 `UUPSUpgradeable`，具体 SY adapter 通过该 base 取得 upgrade authority，不重复继承 UUPS。
- oracle-backed SY upgradeable variants 使用 mutable `exchangeRateOracle` storage 与 `setExchangeRateOracle(address)` onlyOwner 入口（换指针保留已存 rate anchor）；基类 `OutrunL2OracleBackedSYUpgradeable` 同一 ERC-7201 storage 另持锚点偏差熔断状态（rate anchor 值 + anchor timestamp + 三个熔断参数 `maxDropBps`/`riseBpsPerHour`/`maxRiseCapBps`）：`commitRateAnchor()` 为 permissionless 带内推进入口，`resetRateAnchor()` / `setRateBreakerParams(...)` 为 owner-only（语义真源 `docs/spec/yield/oracles-and-integrations.md`「边界」锚点偏差熔断条目）；`OutrunExchangeOracleAdapter` 自身仍是非 upgradeable、可重部署 helper。

### 1.6 路由层

- `src/router/OutrunRouter.sol`
- `src/router/interfaces/IOutrunRouter.sol`
- `src/router/interfaces/IMemeverseLauncher.sol`
- `src/router/interfaces/IPOLendGenesis.sol`
- 把 token <-> SY <-> CDP 仓位、PSM 兑换组合为单次入口，并承载 memeverseLauncher genesis 集成。
- genesis 为双路径：路径 A（PSM 门）`OutrunRouter.sol::genesisByPSM` 以 reserve token 经 PSM 1:1 面值铸 uAsset 后全额交 launcher（无仓位、无债务，router 侧后置断言）；路径 B（CDP 门）双计价入口——`OutrunRouter.sol::genesisByToken`（token 计价正门）/ `OutrunRouter.sol::genesisBySY`——为薄转发便利层，转发至 SP 原生物理门 `OutrunStakingPositionUpgradeable.sol::stakeForGenesis`（面值/价值平价铸出，uAsset 铸给 SP 自身、交易内全额交 launcher，SP 侧后置断言；任意 EOA/合约可直调 SP，router 非必经）。自由质押入口（`stakeFromToken`/`stakeFromSY`）随 v1 genesis-only 决策删除。双门之外另有杠杆创世门 `OutrunRouter.sol::leveragedGenesisByPSM`：reserve token 经 PSM 面值铸 uAsset 后全额作为 Memeverse 侧 POLend 杠杆创世利息（借出额度记 `genesisUser`），无仓位、无 launcher 交付，`polend` 地址经 owner 测试期 setter 登记（生产冻结 immutable，完整行为见 `docs/spec/router/router-and-user-flows.md`「杠杆创世门」节）。单腿预购 `OutrunRouter.sol::preorderByPSM` 使用 PSM 费后铸出额。两个通用组合入口 `OutrunRouter.sol::genesisAndPreorder` / `OutrunRouter.sol::leveragedGenesisAndPreorder` 编排多来源资金，单笔原子完成创世+预购——UAsset/Psm 来源腿由 router 自身持有并消费中间 uAsset（非薄转发），Stake 来源创世腿仍薄转发 SP（router 不经手 uAsset）。Credit 改用 `leveragedGenesisWithCreditAndPreorderByUAsset` 或 `leveragedGenesisWithCreditAndPreorderByPSM`，直接从调用账户向 POLend 付券，随后为同一账户预购（行为见 `docs/spec/router/router-and-user-flows.md`「组合参与入口（创世+预购）」节）。
- `OutrunRouter` 不进入 upgradeable product surface；仍保持非 upgradeable、可重部署 helper，并通过参数或配置调用 proxy-backed uAsset / SY / position / PSM。
- target registry 由 owner 在 pre-mainnet wiring 阶段配置：`OutrunRouter.sol::setTrustedSY` 登记 SY，`OutrunRouter.sol::setTrustedSP` 登记并校验 `SP -> SY` canonical pair，`OutrunRouter.sol::setPsmForUAsset` 登记创世与预购共用的 `(uAsset, reserveToken) -> PSM` 配对绑定（现状即配对三参登记）；router 在相应腿拉款或精确 approve 前拒绝未登记或不匹配的 target。registry 为 owner 持续 live 能力，不随主网上线冻结移除（见 `docs/spec/protocol.md`「router」）。

### 1.7 集成与 Oracle 层

- `src/integrations/aave/interfaces/IAToken.sol`
- `src/integrations/aave/interfaces/IAaveV3Pool.sol`
- `src/integrations/aster/interfaces/IAsBnbMinter.sol`
- `src/integrations/aster/interfaces/IYieldProxy.sol`
- `src/integrations/etherfi/interfaces/IDepositAdapter.sol`
- `src/integrations/etherfi/interfaces/ILiquidityPool.sol`
- `src/integrations/etherfi/interfaces/IWeETH.sol`
- `src/integrations/lido/interfaces/IStETH.sol`
- `src/integrations/lido/interfaces/IWstETH.sol`
- `src/integrations/lista/interfaces/IListaStakeManager.sol`
- `src/integrations/sky/interfaces/IPSM3.sol`
- `src/libraries/oracle/OutrunExchangeOracleAdapter.sol`
- 外部协议最小 interface 与 adapter 调用封装；oracle adapter 的校验语义与错误面以 `docs/spec/yield/oracles-and-integrations.md` 为准。
- `OutrunExchangeOracleAdapter` 不部署在 proxy 后；需要更换 oracle normalization 规则时部署新 adapter，再由 oracle-backed SY proxy 的 owner 更新 `exchangeRateOracle`——换指针保留已存 rate anchor，换入源仍须对旧锚点通过带界；owner 采纳量级合法不同的新源走显式 `resetRateAnchor()`。
- 后续执行 adapter / integration 相关任务时，以 `find src -type f` 得到的当前文件树和 `.harness/policy.json` 分类为准；本文件提供架构背景，不覆盖实际文件存在性与 harness surface 分类。

### 1.8 底层库

- `src/libraries/TokenHelper.sol`
- `src/libraries/SYUtils.sol`
- `src/libraries/AaveAdapterLib.sol`
- `src/libraries/ArrayLib.sol`
- `src/libraries/AutoIncrementIdUpgradeable.sol`
- `src/libraries/GenesisGateLib.sol`
- `src/libraries/WadRayMath.sol`
- 跨业务域共享的 token 传输、汇率换算、重入保护、数组操作、ID 生成、genesis 物理门守恒断言、错误定义等基础工具。`GenesisGateLib.sol` 为三条 genesis 入口（路径 A / 路径 B / 杠杆创世门）共用的安全承载闸门（`assertFullConsumption`，见 §2.8/§3）。
- 当前 helper 中 `TokenHelper.sol` 继承 vendored OpenZeppelin `ReentrancyGuardTransient.sol`（`@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol`），该 guard 使用 EIP-1153 transient storage；部署目标链必须支持 EIP-1153。

### 1.9 Upgradeable deployment model

当前 state-bearing product 使用 UUPS + `ERC1967Proxy`：

- proxy-backed：`OutrunUniversalAssetsUpgradeable`、`OutrunStakingPositionUpgradeable`、`OutrunPSMUpgradeable`、`OutrunUSRVaultUpgradeable`、全部 SY adapter upgradeable variants。
- non-upgradeable / redeployable：`OutrunRouter`、`OutrunExchangeOracleAdapter`、interfaces、pure libraries、外部协议 interface。
- deployment flow：部署 implementation，编码 initializer calldata，部署 `ERC1967Proxy(implementation, initData)`，把 proxy address 作为产品地址写入后续 wiring。
- owner：单一 protocol owner 为 multisig（部署期 owner 取值约束见 `docs/deployment.md`「关键约束」），主网前按其「治理操作 timelock 评估提示」收敛为 timelock/multisig（timelock 处于产品合约外治理层）；产品合约内无 timelock、无新增 governance module。
- upgrade authority：每个 UUPS product 的 `_authorizeUpgrade(address)` 由 `onlyOwner` 保护，只暴露 UUPS base 的 `upgradeToAndCall`。
- initializer boundary：构造参数迁移到 `initialize(...)` / `__..._init(...)`，implementation constructor 禁用 initializers。LayerZero endpoint 与 local decimals 是 `OutrunOFTUpgradeable` 继承官方 upgradeable OFT/OApp 路径所需的 implementation-level constructor 参数，每个 endpoint / local-decimal 配置部署一个 implementation。
## 2. 关键资金流

### 2.1 Token / Native -> SY

owner 先登记 trusted SY；用户授权 router -> router 校验 SY registry -> 从调用者拉取 tokenIn -> 调用 SY.deposit() -> SY 份额 mint 给 receiver。

### 2.2 SY -> Token

router 路径先校验 trusted SY，再把 SY 转入 SY 合约地址（直调路径份额留在调用者账户、不转入）-> 调用 `SYBaseUpgradeable.sol::redeem`（该 SY 实例须由 owner 将当前 router 配置为 trusted router caller）-> adapter `_redeem` 先把目标 token 交付给 receiver -> 随后 burn SY 份额（router 路径从 `address(this)` 烧、直调路径从 `msg.sender` 烧）。非 trusted caller 传入 `burnFromInternalBalance=true` 会回退；`false` 直兑路径保持 caller 余额扣除。重入安全由 `redeem` 的 `nonReentrant` 保证。

### 2.3 Token / SY -> CDP 开仓（自由质押路径，已随 v1 genesis-only 决策删除）

`stakeFromToken` / `stakeFromSY` 与 SP 自由借贷入口 `stake()` 随 v1 删除；CDP 开仓唯一入口为 genesis 路径 B 的 SP 原生物理门（§2.8）。

### 2.4 CDP redeem（任意时刻按比例双腿销债）

position owner 授权 uAsset -> `OutrunStakingPositionUpgradeable.sol::redeem` -> 本金腿经 `uAsset.repay` burn 并冲销 minter 台账、利息腿 transfer 给 `protocolTreasury` -> 减记 `syStaked`（full redeem 删除仓位）-> 输出 SY（直转）或经 `SY.redeem` 换目标 token。partial redeem 按比例双腿、不得清空本金留 SY。

### 2.5 JIT 清算与 CollSurplus 领回（已随 v1 无清算决策删除）

v1 链上不设清算、LTV 或再融资机制；仓位出清唯一通道为 owner `redeem`（§2.4）。风险承接见 §7 风险模型。

### 2.6 PSM 双向兑换（reserve <-> uAsset，现状即单实例单储备）

用户带 reserve（ERC20 approve 或 NATIVE `msg.value`）-> `OutrunPSMUpgradeable.sol::mint` -> PSM 拉入 reserve、经 `uAsset.reserveMint` 铸出 uAsset 给用户；反向前用户对 PSM approve uAsset -> `OutrunPSMUpgradeable.sol::redeem` -> 经 `uAsset.reserveBurn` 销毁并付出 reserve（费率折算与 `stockCap` 约束口径以行为规格真源 `docs/spec/psm/peg-stability-module.md` 为准）。mint 豁免 minter 债务台账。

### 2.7 USR 存取（uAsset <-> suToken）

uAsset 持有人 -> `OutrunUSRVaultUpgradeable` ERC4626 `deposit` / `mint`（资产转入步）-> 按当前指数铸 suToken 份额；`withdraw` / `redeem` 按份额与当前指数结算付出 uAsset。owner 经 `OutrunUSRVaultUpgradeable.sol::fund` 注资计息预算、`::setUsrRate` 设族利率（计息指数口径、付出边界与参数边界以行为规格真源 `docs/spec/usr/usr-vaults.md` 为准）。

### 2.8 Genesis 入口（PSM 门 / CDP 门 / 杠杆创世门）

- 路径 A（PSM 门）：用户带 reserve token -> `OutrunRouter.sol::genesisByPSM` -> router 校验 `psmForUAsset` registry -> PSM 铸出 uAsset 给 router -> router 精确 approve 并调用 `launcher.genesis`，launcher 拉走全额铸出量，router 侧后置断言余额回基线且 allowance 归零；无仓位、无债务。
- 路径 B（CDP 门，双计价入口，薄转发便利层）：用户带 token（`OutrunRouter.sol::genesisByToken`，token 计价正门，router 先经 `SY.deposit` 换 SY）或 SY（`OutrunRouter.sol::genesisBySY`）-> router 校验 `trustedSYForSP`、拉入资产并精确 approve 给 SP -> 转发 `OutrunStakingPositionUpgradeable.sol::stakeForGenesis`——SP 侧原生物理门完成开 CDP 仓位（`genesisUser` 为 position owner、面值/价值平价铸出）、uAsset 铸给 SP 自身、对 SP 侧 `genesisLauncher` 精确 approve、`launcher.genesis` 原子交款与后置断言（余额回铸出前基线且 allowance 归零，否则 `GenesisUAssetNotConsumed` 整笔回滚）；router 在路径 B 不触碰 uAsset，任意 EOA/合约也可绕过 router 直接调用 `stakeForGenesis`（组合性）。
- 杠杆创世门（双门之外的第三入口）：用户带 reserve token -> `OutrunRouter.sol::leveragedGenesisByPSM` -> router 校验 `psmForUAsset` registry 与 `polend` 登记、复读 verse ↔ uAsset 配对 -> PSM 铸出 uAsset 给 router -> router 精确 approve 并调用 `IPOLendGenesis.leveragedGenesis`，POLend 拉走全额铸出量作为杠杆创世利息、借出额度记 `genesisUser`，router 侧后置断言余额回基线且 allowance 归零；无仓位、无 launcher 交付（完整行为见 `docs/spec/router/router-and-user-flows.md`「杠杆创世门」节）。

## 3. 系统架构图

### 3.1 合约依赖树

方向: `→` 表示"依赖 / 调用"，`⟶` 表示"extends(继承)"。

#### uAsset 继承链

```
OutrunUniversalAssetsUpgradeable (concrete)
  ⟶ Initializable                       ← openzeppelin-upgradeable
  ⟶ IUniversalAssets (interface)
  ⟶ OutrunOFTUpgradeable (abstract)
    ⟶ OFTCoreUpgradeable                ← @layerzerolabs/oft-evm-upgradeable
    ⟶ OutrunRateLimiterUpgradeable
    ⟶ OutrunERC20PausableUpgradeable
      ⟶ OutrunERC20Upgradeable
      ⟶ PausableUpgradeable             ← openzeppelin-upgradeable
      ⟶ OwnableUpgradeable              ← openzeppelin-upgradeable
  ⟶ UUPSUpgradeable                     ← openzeppelin-upgradeable
```

#### Position 继承链

```
OutrunStakingPositionUpgradeable (concrete)
  ⟶ IOutrunStakeManager (interface)
  ⟶ AutoIncrementIdUpgradeable
  ⟶ TokenHelper
  ⟶ PausableUpgradeable                ← openzeppelin-upgradeable
  ⟶ OwnableUpgradeable                 ← openzeppelin-upgradeable
  ⟶ UUPSUpgradeable                    ← openzeppelin-upgradeable
  依赖:
    → IUniversalAssets (uAsset)          mint / repay（本金腿 burn + 台账冲销）
    → IStandardizedYield (SY)            exchangeRate / redeem
    → IMemeverseLauncher                 genesis（stakeForGenesis 物理门交款）
    → SYUtils
    → GenesisGateLib                     assertFullConsumption（genesis 物理门全额消费断言，SP/Router 双侧三入口共用）
```

#### PSM 继承链

```
OutrunPSMUpgradeable (concrete)
  ⟶ IPSM (interface)
  ⟶ TokenHelper
  ⟶ OwnableUpgradeable                 ← openzeppelin-upgradeable
  ⟶ UUPSUpgradeable                    ← openzeppelin-upgradeable
  依赖:
    → IUniversalAssets (uAsset)          reserveMint / reserveBurn（储备铸烧，豁免 minter 台账）
    → IERC20 (reserve tokens)            transferFrom / transfer / decimals
```

#### USR vault 继承链

```
OutrunUSRVaultUpgradeable (concrete)
  ⟶ IUSRVault (interface)
  ⟶ TokenHelper
  ⟶ ERC4626Upgradeable                  ← openzeppelin-upgradeable
  ⟶ OwnableUpgradeable                 ← openzeppelin-upgradeable
  ⟶ UUPSUpgradeable                    ← openzeppelin-upgradeable
  依赖:
    → ERC20（资产 uAsset）              transfer / transferFrom / balanceOf（偿付封顶读余额）
```

#### Router 依赖扇出

```
OutrunRouter (concrete)
  ⟶ IOutrunRouter (interface)
  ⟶ Ownable                            ← openzeppelin
  依赖:
    → IStandardizedYield               deposit / redeem / preview*
    → IOutrunStakeManager              stakeForGenesis / preview*
    → IPSM                             mint（创世和预购的 Psm 路径共用 `OutrunRouter.sol::_psmMintForRouter`）
    → IMemeverseLauncher               genesis / preorder / getUAssetByVerseId
    → IPOLendGenesis                   leveragedGenesis / marketUAsset / launcher / leveragedGenesisWithCreditFor
    → TokenHelper
    → GenesisGateLib                   assertFullConsumption（genesis 物理门全额消费断言，SP/Router 双侧三入口共用）
```

#### SY Adapter 统一结构

```
Concrete Adapter (e.g. OutrunAaveV3SYUpgradeable)
  ⟶ SYBaseUpgradeable (abstract)
    ⟶ IStandardizedYield (interface)
    ⟶ OutrunERC20PausableUpgradeable
      ⟶ OutrunERC20Upgradeable
      ⟶ PausableUpgradeable             ← openzeppelin-upgradeable
      ⟶ OwnableUpgradeable              ← openzeppelin-upgradeable
    ⟶ TokenHelper
    ⟶ UUPSUpgradeable                   ← openzeppelin-upgradeable
Concrete Adapter (e.g. OutrunL2StakedTokenSYUpgradeable / OutrunL2WstETHSYUpgradeable)
  ⟶ OutrunL2OracleBackedSYUpgradeable (abstract)   ← L2 oracle 接线 + 1:1 helpers + assetInfo
    ⟶ SYBaseUpgradeable (abstract)                 ← 子链同上方 Aave 条目
  依赖:
    → IExchangeRateOracle              getExchangeRate()

OutrunExchangeOracleAdapter
  → AggregatorInterface                latestRoundData()
  → IExchangeRateOracle
```

### 3.2 全局调用关系图

#### 3.2.1 合约调用关系

```
  User (EOA / ECA) / Owner (multisig)
  approve(router / position / SY / PSM / USR vault, ...)
       │
   ├────────┬─────────────┬──────────────┬───────────┬───────────┬─────────────────┐
   ▼        ▼             ▼              ▼           ▼           ▼                 ▼
+--------+ +-----------+ +------------+ +---------+ +---------+ +--------------+ +-----------+
| Router | | SYBase +  | | Outrun     | | Outrun  | | Outrun  | | IMemeverse   | |  LayerZero |
|        | | Adapters  | | StakingPos | | PSM     | | USR     | | Launcher     | |  Endpoint  |
|mintSY  | | deposit   | | stakeFor-  | | mint    | | Vault   | | (external)   | | (external) |
|redeemSy| | redeem    | | Genesis    | | redeem  | | deposit | | genesis      | +-----------+
|genesis | | preview*  | | redeem     | | quote*  | | redeem  | +--------------+
|  A/B   | | exchange- | |            | |         | | fund /  |
|        | | Rate      | |            | |         | | setUsr- |
|        | |           | |            | |         | | Rate    |
+---┬----+ +-----┬-----+ +-----┬------+ +----┬----+ +----┬----+
    │            │             │           │           │
    └────────────┴──────┬──────┴───────────┴─────────────┴──┘
                        ▼
            +---------------------------+
            | OutrunUniversalAssets     |
            | (uAsset, per 族)          |
            | ·mint      (minter cap)   ├──► OutrunOFT _debit / _credit ──► LayerZero
            | ·repay                    |
            | ·reserveMint / reserveBurn│            (PSM 储备路径，豁免台账)
            | ·setReserveMinter /       │
            |  setMintingCap (owner)    │
            +---------------------------+
```

本图为调用主干摘要，非穷举：Router→Position（`genesisBySY`/`genesisByToken` → `stakeForGenesis`）、Router→PSM（`genesisByPSM` / `leveragedGenesisByPSM` → `IPSM.mint`）与 Position→Launcher（`stakeForGenesis` → `launcher.genesis`；Router 仅路径 A `genesisByPSM` 直调 launcher）等编排调用未画出，完整调用清单见 §3.2.2 表与 §3.1 依赖扇出。

#### 3.2.2 调用关系说明

| Caller | Callee | 入口 |
| --- | --- | --- |
| Router | SY | `mintSYFromToken` → `SY.deposit`；`redeemSyToToken` → `SY.redeem` |
| Router | PSM | 创世或预购使用储备时，按 `psmForUAsset` 配对寻址，经 `OutrunRouter.sol::_psmMintForRouter` 调用 `IPSM.mint` |
| Router | POLend | 杠杆创世复读 `marketUAsset`。实付利息经 `leveragedGenesis` 从 Router 扣 uAsset。Credit 专用入口另复读 `launcher`，经 `leveragedGenesisWithCreditFor` 从用户扣券，要求 POLend 已信任该 Router |
| Router | Position | `genesisBySY`/`genesisByToken` → `stakeForGenesis`（路径 B 双入口薄转发，面值 CDP 开仓） |
| Router | Launcher | 普通创世调用 `genesis`，单腿预购和组合入口调用 `preorder`。Router 交付 uAsset 时精确授权、断言全额消费，组合入口经 `getUAssetByVerseId` 解析币种 |
| Position | Launcher | `stakeForGenesis` → `launcher.genesis`（路径 B；SP 侧精确 approve 后全额消费，后置断言） |
| Position | uAsset | `stakeForGenesis` → `mint`；`redeem` 本金腿 → `repay` |
| Position | SY | `redeem` → `SY.redeem`（非 SY tokenOut 时经 adapter 兑换） |
| PSM | uAsset | `mint` → `reserveMint`；`redeem` → `reserveBurn`（豁免 minter 债务台账） |
| 用户 / Owner | USR vault | ERC4626 `deposit`/`mint`/`withdraw`/`redeem`（公开）；`fund`/`setUsrRate`（owner-only） |
| Adapter | External Protocol | deposit → `supply`/`wrap`/`deposit`/`depositETHForWeETH`/`swapExactIn`/`mintAsBnb`；redeem → `withdraw`/`unwrap`/`redeem`/`swapExactIn`；或 1:1 直付 |
| OutrunOFT | LayerZero | `_toSD` 编码消息；`_debit` burn 本链；`_credit` mint 远端 |

Router 复合路径会透传或校验用户传入的 slippage floors：`minSyOut` 约束 token -> SY，`minUAssetMinted` 约束 genesis 路径 B 输出，`minTokenOut` 约束 redeem 输出；PSM 路径输出确定性（面值 1:1 减费率），无 minOut 参数。

### 3.3 资金流方向

本节为 §2 各资金流的图示化对照，语义以 §2 为准。

方向标注: `token/token → SY` 表示资金从调用者流入 SY。

```
入金路径 (token -> SY):

  User tokenIn  ──approve──► Router ──transferFrom──► Router
                                                         │
                                                    deposit
                                                         ▼
  User tokenIn  ──approve──► Adapter/SY ──transferFrom──► Adapter
                                                         │
                                                   deposit → external supply
                                                         │
                                                    mint SY shares
                                                         ▼
                                                   User receives SY

CDP 开仓 (SY -> uAsset，v1 唯一入口 stakeForGenesis，面值/价值平价):

  SY ──transferFrom──► Position ──exchangeRate 两段 down 面值──► mintedUAsset
                                                        │
                                                   mint uAsset（minter 台账 +principalDebt，铸给 SP 自身）
                                                        ▼
                                                  launcher.genesis 交易内全额消费

CDP 赎回（双腿销债）:

  Position owner uAsset ──approve──► Position
    → 本金腿 repay(burn) + 冲销 minter 台账
    → 利息腿 transfer → protocolTreasury（v1 零费下恒 0）
    → 输出 SY（直转）或经 SY.redeem → token to receiver

（JIT 清算资金流随 v1 无清算决策删除；仓位出清唯一通道为 owner redeem）

PSM 兑换（储备 ↔ uAsset，面值 1:1 减费率）:

  reserve（ERC20 / NATIVE）──mint──► PSM ──reserveMint──► uAsset to 用户
  uAsset ──approve + redeem──► PSM ──reserveBurn──► reserve to 用户

USR 存取:

  uAsset ──deposit──► USR vault ──按 accrualIndex 铸份额──► suToken
  suToken ──redeem──► USR vault ──按 accrualIndex 结算──► uAsset（余额为硬边界）
  Owner uAsset ──approve + fund──► USR vault（计息注资，只进不出）

Genesis 入口（双门与双门之外的杠杆创世门）:

  路径 A: reserve ──genesisByPSM──► PSM.mint ──reserveMint──► uAsset(router) ──► launcher.genesis
          （无仓位、无债务；router 侧后置断言全额消费；PSM 行供给）
  路径 B: token ──genesisByToken──► SY.deposit ──SY──► SP.stakeForGenesis ──mint──► uAsset(SP) ──► launcher.genesis
          SY ────genesisBySY───► SP.stakeForGenesis ──mint──► uAsset(SP) ──► launcher.genesis
          （router 薄转发、不触碰 uAsset；genesisUser 承担 CDP 债务，面值铸出；SP 侧后置断言全额消费；CDP 行供给）
  杠杆门: reserve ──leveragedGenesisByPSM──► PSM.mint ──reserveMint──► uAsset(router) ──► POLend.leveragedGenesis（杠杆创世利息）
          （无仓位、无 launcher 交付；借出额度记 genesisUser；router 侧后置断言全额消费；PSM 行供给）
```

### 3.4 设计约束

- Router **不承担**独立资金池角色，所有资金来自调用者（caller-funded pull 模式）。
- Router 的 target registry 是部署期安全边界：`OutrunRouter.sol::setTrustedSY(SY, false)` 会立即阻断直接 SY 路径及引用该 SY 的 SP 路径，但不自动清除 pair mapping；撤销时应显式 `OutrunRouter.sol::setTrustedSP(SP, address(0))`；路径 A 的寻址 registry 为 `OutrunRouter.sol::setPsmForUAsset`（按 `(uAsset, reserveToken)` 配对，现状即配对三参登记），撤销置零地址阻断该配对的 `OutrunRouter.sol::genesisByPSM` 与 `OutrunRouter.sol::leveragedGenesisByPSM`（两入口共享同一 registry 查表）。
- 用户也**可直接调用** `SYBaseUpgradeable.sol::deposit`/`redeem`、`OutrunStakingPositionUpgradeable.sol::stakeForGenesis`/`redeem`、`OutrunPSMUpgradeable.sol::mint`/`redeem` 与 USR vault 的 ERC4626 公开面，无需经过 Router；直兑 `redeem(..., false)` 从调用者余额烧份额，`redeem(..., true)` 只对每个 SY 实例 owner 配置的 trusted router caller 开放。
- uAsset 供给共三条路径：CDP（position 层，经 `mint`/`repay` 记 minter 台账）、PSM（储备铸烧路径，豁免台账）、POLend（Memeverse 侧杠杆创世，不在本仓库实现）；三行对账式见 `docs/spec/position/accounting.md` §10.2，跨仓库接线约束见 `docs/spec/protocol.md`「跨仓库接线约束（Memeverse/POLend）」。
- uAsset.mint 是公开函数，但受 owner 配置的 mintingCap 约束，不是任何人都能铸造；储备铸烧路径不受 mintingCap 约束，受储备 minter 登记表（`setReserveMinter`）约束，PSM 侧 kill switch 为撤销该登记。
- Position 合约本身必须先在 uAsset 上被授予 mintingCap，才能继续铸造。

## 4. 文档分层（Doc Layering）

本节是文档分层、规范文本分类、ADR 机制与冲突状态机的唯一 home；其他文件只引用本节，不复述规则正文（OutStake 无独立 canonical-home index）。

当前文档系统按四层组织：

1. Harness Contract 层（流程、路由、验证与阻断的机器真源）
   - `AGENTS.md`
   - `CLAUDE.md`
   - `.harness/**`（policy / schemas / runtime / baselines）
   - `script/harness/**`
   - `README.md`
   - `.github/workflows/**`
   - `.githooks/**`
   - `.claude/settings.json`
   - `docs/TRACEABILITY.md`
   - `docs/VERIFICATION.md`
   - `docs/SECURITY_AND_APPROVALS.md`
   - `docs/testing-and-evidence.md`
2. Product Truth 层（产品应当怎样的当前 approved revision）
   - `docs/spec/**`（全部；索引与规范语言约定见 `docs/spec/README.md`）
   - `docs/ARCHITECTURE.md`（本文件：系统级模块地图）
   - `docs/GLOSSARY.md`（术语表）
   - `docs/implementation-map.md`（surface 表格索引）
   - `docs/deployment.md`（部署入口与环境变量）
3. Decision 层（意图变更）
   - 载体：用户明确指令或批准计划，记录于 `.harness/runtime/main-session-contract.md` 授权证据协议（授权来源 + selected spec files + 批准行为）；Human 为批准主体。
   - 架构决策记录：`docs/adr/**`（Git 追踪，`local_only: false`，随仓库分发；见 §4.4）。
   - Decision 只记录意图；只能经规范修订记录进入 Product Truth，本身不能直接充当规范真源，也不得绕过 Harness Contract。
4. Implementation Evidence 层（规则落地证据）
   - `src/**`
   - `test/**`
   - `script/**`（部署脚本，非 `script/harness/**`）
   - `deployments/**`
   - gate / 部署命令产物
   - 说明与机器证据入口：`docs/IMPLEMENTATION_EVIDENCE.md`（不构成第二真源）

### 4.1 按问题域定权威

- 流程 / 路由 / 验证 / 阻断 → Harness Contract 层（`.harness/policy.json` 与 `script/harness/gate.sh` 的机读结果优先）。
- 产品应当怎样 → Product Truth 层当前 approved revision（`docs/spec/**` + 本层列出的产品根文档）。
- 现在实际怎样 → Implementation Evidence 层当前 revision 的可复现验证（代码、测试、gate、部署产物）。
- 意图变更 / 架构决策 → Decision 层（授权证据协议与 Git 追踪的 `docs/adr/**`），受 Harness Contract 层约束。

### 4.2 规范文本的分类与校验

- 规范性规则：Product Truth 层的应然规则，正文默认具有规范性；规范用语使用 `必须` / `不得` / `应当` / `不应` / `可以`（语义对齐 RFC 2119 / RFC 8174），只能经规范修订改变。不得使用行内证据标签或行内规范性标签；规则不需要行内徽章证明其规范性。
- 实现事实与证据：当前实现状态、测试覆盖、部署产物与 gate / CI 结果属于 Implementation Evidence 层（说明入口 `docs/IMPLEMENTATION_EVIDENCE.md`），不是第二真源，不写入 Product Truth 正文作为行内证据断言。Product Truth 可保留指向代码的 `File.sol::<symbol>` 可追溯性引用（测试写作 `*.t.sol::<test>`）。
- 缺口 / 状态标记：`[目标规范]`（目标规则）、`[未知]`（未知缺口）、`[已知缺口]`（已知缺口）不构成当前一致性要求。段落含任一标记时该段为跳过段，其中的代码引用整体跳过（不校验、不入结果）；标记不替代规范语义评审。环境事实不写入 Product Truth 规范正文，真实部署 / 环境值由生成部署产物或运维文档（如 `deployments/`、`docs/deployment.md`）承载。

检查范围是 `docs/spec/**/*.md` 加 policy `orchestration_rules.spec_anchors.product_truth_root_docs` 列出的根文档（当前为 `docs/ARCHITECTURE.md`、`docs/GLOSSARY.md`、`docs/implementation-map.md`、`docs/deployment.md`）；fenced code block 内的示例文本不参与锚点提取。`script/harness/check-spec-anchors.sh` 校验所有非跳过段落中的 `File.sol::<symbol>` 引用；引用仅作可追溯链接，校验状态 `current` / `stale` / `missing` 由 checker 派生而非手写。

扫描路径信任边界（fail-closed）：扫描 `docs/spec` 树前，`docs/spec` 目录自身必须解析真实路径并位于仓库根内；遍历中遇到的每个目录和符号链接在进入或读取前同样必须解析真实路径并位于仓库根内。解析到仓库根外或无法解析（含断链）的符号链接——无论文件或目录目标，以及 `docs/spec` 自身解析到仓库根外、断链、无法解析或读取失败——必须以配置或读取错误失败关闭（checker 以 exit 2 非零终止，gate 记录 `spec_anchor_broken` 并按 `hard_block_on_broken` 决定是否阻断：true 时 verdict `fail`，false 时仅 warning），不得静默跳过，也不得读取仓库根外文件。仓库根内的目录符号链接必须在真实路径去重与环检测下遍历；非符号链接条目与指向仓库根内目标的文件符号链接维持既有行为。

锚点路径解析 fail-closed：去掉前导 `./`；拒绝绝对路径、`..` 段与越界 symlink（记为 `missing_file` violation，不读取 root 外文件）。`src/` / `test/` / `script/` 前缀或相对路径实际存在者为 local；local 前缀不存在即 `missing_file`；否则按 basename 在 `src`/`script`/`test` 中找候选，找不到时若锚点文件路径匹配 policy `external_allowlist` 正则则为 external（跳过，不入 `anchors`、不算可解析锚点、不产生 violation、不产生 `current`），不匹配则 `missing_file`。符号解析先在被引文件 / basename 候选的去注释与去字符串文本中做 `\b<symbol>\b` 匹配；未命中时仅沿该文件 import 闭包（递归相对路径 import、`<root>/remappings.txt` 映射与 `lib/` 路径）查找 function / modifier / contract / interface / library / struct / enum / error / event / constant / immutable / 变量声明，禁止全仓或 `test/` 回落；符号找不到或 import 无法解析均记 `missing_symbol`。被引 `*.t.sol` 且符号以 `test` / `invariant` 开头时，必须在被引 `.t.sol` 文件内声明 `function <symbol>`（不回落），否则 `missing_test_symbol`；`.t.sol` 的其他符号按普通锚点处理。

校验输出 `anchors: [{doc, anchor, status}]`（按 doc+anchor 去重，不含 external）、`violations` 与 `checked_anchors`（校验的锚点出现次数，同一锚点重复出现按次计）。anchor 状态：resolved=`current`，未解析但命中 baseline=`stale`，未解析且未命中=`missing`；`missing` anchor 记入 `violations`（`{doc, anchor, reason}`），`stale` 不入 `violations`。未豁免的 `missing` 使检查以非零退出；stale baseline 条目仅打印容忍提示。

baseline 路径优先级为 CLI `--baseline`、policy `orchestration_rules.spec_anchors.baseline`、默认 `script/harness/spec-anchors-baseline.json`。baseline 加载校验 JSON 对象、`version === 2` 与 `unresolved_anchors` 数组，null / 损坏 / 不可读均以退出码 2 失败。格式：`unresolved_anchors` 条目 `{doc, anchor, reason}`，仅记录未解析锚点。`--update-baseline` 写入所有 unresolved anchors；默认拒绝相对旧 baseline 新增 anchor key（列出新增项并以退出码 1 拒绝写入），仅 `--accept-new` 允许新增；删除条目允许。写入后基于新 baseline 重新计算 report 与 summary（`ok` / `violations` / `baseline_used` 必须与写入后一致），仍有残留违规则退出码 1。正常模式未豁免 `missing` 退出码 1。

baseline 属受审配置变更：流程约定 shrink-only，gate verify 额外执行增长守卫——当 changed files 含 policy baseline 路径、`git -C <repo> show HEAD:<baseline>` 旧 baseline 存在且新 baseline 新增 anchor key 时，除非 `SPEC_BASELINE_GROWTH_APPROVED=1`，gate 追加 blocking finding `spec_baseline_growth`（error，置 `verification_failed`）；旧 baseline 不存在时只记 info residual risk 不阻断。

### 4.3 冲突状态机（fail-closed）

- 规范规则与实现不一致 = conformance failure。语义层面的规范-实现冲突或规范不可判定由 main session / `spec-reviewer` / review 发现并 fail-closed 停止当前工作，记录于 main session 的文档轮结论 / 授权证据记录（字段：冲突规范条款、实现证据 `File.sol::<symbol>`、判定出口 (a)/(b)）。gate 自动阻断可机检子集（`spec_ownership_missing`、`spec_anchors.enabled=true` 且 `hard_block_on_broken=true` 时的未豁免 `missing` 锚点、baseline 增长 `spec_baseline_growth` 等），不宣称自动检测语义 mismatch。
- 合法出口只有两条：(a) 修实现 / 测试，使其符合当前 approved 规范（无需 Decision，但须记录冲突判定）；(b) Decision 记录意图变更 → 修订规范 → `spec-reviewer` 通过 → 同一变更集内改实现（当 Decision 导致实现行为变更时）。纯规范澄清无需实现变更时只修订规范。
- 不得静默偏向任一侧；不存在「spec 优先」或「src 优先」的自动裁决；必须记录冲突判定并按两条出口之一处理。
- 代码引用锚点校验失败时对应锚点变为 `stale` / `missing`；在 `spec_anchors.enabled=true` 且 `hard_block_on_broken=true`（当前 policy）时，未豁免 `missing` 锚点在 gate 校验中产生 `spec_anchor_broken` 并置 verdict fail，直到重新绑定锚点或恢复实现；`hard_block_on_broken=false`（非当前 / 不受支持配置）时仅记录 finding 且 `spec_anchors_status=fail`，不置 verdict fail；同文档中的规范性规则不因此失效。
- 规范自相矛盾或不可判定 → invalid spec 阻断，要求改写为可判定规则；语义变更由 Decision 层拍板。
- `spec-reviewer` 时序：文档轮实际更新任何 Product Truth 文档时，必须在任何 code writer 之前 dispatch `spec-reviewer`；若文档轮全部结论为 no-update，记录逐项理由后可直接进入后续 writer（不重复 / 不误触发）。`doc_round_required=true` 时必须逐项落账 gate 计算的 `required_spec_docs`（update 或带理由的 no-update）。
- Decision 载体与批准主体按授权证据协议；`spec-reviewer` 结论留存于 review / handoff 记录。

### 4.4 架构决策记录（ADR）

- Git 追踪与决策驱动：`docs/adr/` 纳入 Git 版本控制（`local_only: false`），随代码历史、CI 与审计共享。仅当决策满足 `docs/adr/README.md` 的三问判据（难以回退、存在真实权衡、半年后不看会踩坑）时编写 ADR；日常配置/正则/surface 调整、bug 修复、可逆重构写在 commit message 中。ADR 属 Decision 层记录，不是 Product Truth 规范，也不是实现证据。
- 轻量化格式：文件名为 `docs/adr/NNNN-<slug>.md`（不允许重号，允许跳号以便清理过时条目）；包含 H1 标题（`# ...`）与非空 `## Context`、`## Decision`、`## Consequences`；可选状态 `proposed | accepted | rejected | superseded | deprecated`（YAML frontmatter 或 `- Status:`）。
- 校验与 gate：`script/harness/check-adr.sh` 仅校验命名格式、重号、symlink 越界、H1、必填节与已声明状态。`orchestration_rules.adr.required_paths` 默认为空数组；即便配置路径，gate 对 `adr_required_missing` 仅发射非阻断 `warning` 提醒，永不硬阻断。
- 单向代码隔离：**ADR 可以引用代码**（文件、路径、合约、脚本、符号），保持决策具体可读；反向禁止依然强制：开源 Solidity 注释、NatSpec、error / revert 字符串不得引用 ADR 编号或 `docs/**` 路径（由 `script/harness/check-code-containment.sh` 机械强制）。

## 5. 推荐阅读顺序

1. `CLAUDE.md`（仓库流程与角色约定，5 分钟）
2. `docs/ARCHITECTURE.md`（本文件，先建立层次与边界，5 分钟）
3. `docs/GLOSSARY.md`（术语定义基线，3 分钟）
4. `docs/spec/protocol.md`（系统目标与模块边界；用户流程见 `docs/spec/router/router-and-user-flows.md`，8 分钟）
5. `docs/spec/position/state-machines.md`（stakeForGenesis / redeem 状态机与暂停矩阵，8 分钟）
6. `docs/spec/position/accounting.md`（账务与计息规则，含背书不变式与三行对账式，8 分钟）
7. `docs/spec/access-control.md`（权限边界清单，5 分钟）
8. `docs/spec/router/router-and-user-flows.md`（完整路由路径与边界，10 分钟）
9. `docs/spec/psm/peg-stability-module.md` + `docs/spec/usr/usr-vaults.md`（两条非 CDP 供给/储蓄路径，10 分钟）
10. `docs/spec/yield/yield-adapters.md`（全部 adapter 族实现与缺口，10 分钟）
11. `docs/TRACEABILITY.md` + `docs/VERIFICATION.md`（证据追溯与验证路径）

## 6. 当前已知边界提醒

- uAsset 按 minter 独立记账，不是全局总债务池；PSM 储备铸烧与 OFT 跨链均不触碰 minter 债务台账。
- Router 当前是 pull 模式，不会消费 pre-funded 余额代替调用者出资。
- Genesis 为双路径：路径 A（`OutrunRouter.sol::genesisByPSM`）无仓位无债务，路径 B（`OutrunRouter.sol::genesisByToken`/`::genesisBySY` 双计价入口，薄转发至 SP 原生 `OutrunStakingPositionUpgradeable.sol::stakeForGenesis`）为 CDP 开仓、`genesisUser` 承担债务；两路径铸出量与 launcher 消费量严格相等——路径 A 全额消费断言在 router 侧，路径 B 断言在 SP 侧；双门之外另有杠杆创世门 `OutrunRouter.sol::leveragedGenesisByPSM`（PSM 面值铸出后全额付 Memeverse 侧 POLend 杠杆创世利息，无仓位，router 侧全额消费断言同路径 A 构造、spender 为 `polend`）。
- Position 层无 keeper / harvest / wrap / 自由借贷 / 清算面（已随 v1 删除）；v1 无清算即无清算活性依赖面，仓位出清唯一通道为 owner `redeem`（SY 直出 oracle 无关）。
- CDP 债务按 virtual accrual 按秒复利计息（timestamp 锚定）；v1 全族默认 `duty = 1e27` 零费下 `rate` 恒 `1e27`、债务冻结；加息（`duty > 1e27`）后 SP 暂停期间 `rate` 仍按秒复利增长（暂停是入口熔断，不是计息冻结）。
- 全部 SY adapter 的 deposit/redeem 核心路径在 `test/upgradeable/SYAdaptersUpgradeable.t.sol` 均有 roundtrip 覆盖，但部分由 `SYAdaptersUpgradeable.t.sol::testVaultBackedAdaptersUseDepositRedeemAndExchangeRate`、`SYAdaptersUpgradeable.t.sol::testOracleAndBnbFamiliesCoverRoundtripPreviewAndExchangeRate` 家族共享测试覆盖，非每 adapter 专属；残余边界：oracle-backed L2 族（`OutrunL2WstETHSYUpgradeable`、`OutrunL2StakedTokenSYUpgradeable`）无 fork/primary 证据，个别 roundtrip 分支仍用恒等 mock 汇率，详见 `docs/spec/yield/yield-adapters.md` 证据矩阵。
- Oracle adapter 是精度归一化器（语义以 `docs/spec/yield/oracles-and-integrations.md` 为准）；不实现 deviation bounds；不实现 fallback。v1 无 LTV/清算后，铸造侧率值链上守卫按族分形——oracle fail-closed 栈守 oracle-fed 族，Sky L2 族由 PSM3-SSR 双源偏差守卫守率值，另有族无关零点守卫（背书完整性守卫全集见 §1.2 与 §7，语义真源 `docs/spec/yield/oracles-and-integrations.md`）。
- 跨链 OFT 消息传递的正确性依赖 LayerZero 端点与 peer 配置，不属于本地仓库可直接证明的事实。

## 7. 风险模型（v1 正式声明）

**链上不设保险、清算或再融资机制。** 风险按五层瀑布承接，逐层强度诚实声明：

| 层 | 承接范围 | 强度评估 |
| --- | --- | --- |
| 1. 集成准入标准 | 事前唯一防线 | 标准与裁决见下。已知小例外：LST 削罚可使汇率小幅回撤（历史 ≤1% 量级，Lido/Lista 国库有自补先例）——非黑天鹅形态，模型可吸收，但每个 LST 集成须单独评估 |
| 2. 发行方自救 | 中型事故 | 梯队发行方有真实恢复先例（被盗追回、保险基金、国库回补）；非保证，作为等待期的事故消化方 |
| 3. 协议资金桥接 | 等待期流动性缺口 | 时序风险：v1 协议收入未起量，桥接能力 = 金库存量，前期薄 |
| 4. 收入年金 | 长期坏账 | v1 为政策承诺（协议后续收入优先处理坏账）；v1 已建收入源 = PSM 点差（tin/tout），Memeverse 生态收入属跨仓范围；v2 可编码为收入路由硬优先级 |
| 5. 脱钩社会化 | 终局 | 全部层级耗尽后接受 uAsset 脱钩，持有人承担全部损失，协议后续收入继续用于处理坏账 |

集成准入标准与裁决表（准入标准三要素：(i) 发行方梯队——背景、管理规模、事故应对历史；(ii) 汇率行为尽调——历史最大回撤 + 回补机制；(iii) oracle 栈兼容（oracle-fed 族现有 fail-closed 全集；Sky L2 族为 PSM3-SSR 双源偏差守卫，见 `docs/spec/yield/oracles-and-integrations.md`「边界」）。尽调清单与复审触发条件见 `docs/deployment.md` 运行手册）：

| 家族 | v1 处置 |
| --- | --- |
| Aave / Sky / Ethena / Lido / Lista | 准入（人类已拍板名单） |
| EtherFi | 剔除——多链覆盖论据不成立（独占链仅 Blast/Mode 低活动链）；UETH 族 SY 收敛为 wstETH（Lido，8 链）+ aWETH（Aave，22 链）。adapter 代码保留为 v2 候选：获 A+ 风险评级 + 主要链部署后按标准复评。aWETH 形态当前不在部署脚本布线路径内，UETH 族部署守卫白名单（`SPDefaults.sol::assertFamilySY`）现为 wstETH 单符号，aWETH 接线批次须同批扩白名单（UBNB 双符号分支现已是真实双符号准入，非模板） |
| Aster | 原始评估剔除——准入标准 (i) 不达标（TGE 2025-09，市场考验 <1 年）、(ii) 未验证（高 APY 收益资产无压力周期回撤数据）、(iii) 规模不足（USDF 铸造 ~112.8M）。2026-09 人类再裁决：asBNB 重新准入 v1——UBNB 族双符号（slisBNB+asBNB），adapter 挂名义 1:1 背书对账守卫后随守卫覆盖接入，初始小 mintingCap 起步 |

回锚双管道（脱钩不是单行道）：uAsset 折价 → genesis 借款人买折价 uAsset 还债赎 SY（债赎套利，`redeem` SY 直出保证该通道 oracle 无关）；uAsset 溢价 → PSM 储备放出。借款人与非借款人两条锚定管道并存。

治理救济工具（已存在，无需新增）：`pause`、UUPS 升级、`transferMinterDebt`（修账验收流程已有）、`setMintingCap`/`revokeMinter`（SP 退役路径已有）、PSM 储备。链下恢复 playbook、背书率监控口径与集成复审触发条件见 `docs/deployment.md` 运行手册。
