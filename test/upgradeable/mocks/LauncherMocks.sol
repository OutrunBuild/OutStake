// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.38;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IMemeverseLauncher} from "../../../src/router/interfaces/IMemeverseLauncher.sol";
import {IPOLendGenesis} from "../../../src/router/interfaces/IPOLendGenesis.sol";

/// @dev Minimal probe for the dedicated Credit combo entrypoints so router tests can compile
///      independently of the implementation ABI.
interface ICreditComboProbe {
    error CreditLauncherMismatch(address expected, address actual);

    function leveragedGenesisWithCreditAndPreorderByUAsset(
        uint256 verseId,
        uint256 creditAmount,
        uint256 preorderAmount
    ) external;

    function leveragedGenesisWithCreditAndPreorderByPSM(
        uint256 verseId,
        uint256 creditAmount,
        address reserveToken,
        uint256 amountIn
    ) external payable;
}

/**
 * @title MockGenesisLauncher
 * @notice Mock genesis launcher shared by router and position tests: pulls the exact approved
 *         uAsset amount and records the genesis call.
 * @dev Full mock of the launcher seam both genesis consumers share (`IMemeverseLauncher`:
 *      genesis / preorder with verseId / uint256 amount / user plus the transferFrom pull of the
 *      exact approved amount, and the getUAssetByVerseId binding read). Models no launcher-side
 *      verse bookkeeping beyond the last-call records.
 */
contract MockGenesisLauncher is IMemeverseLauncher {
    error GenesisTransferFailed();

    // IERC20-typed so the mock serves both mock-uAsset and real-uAsset fixtures.
    IERC20 internal immutable uAsset;
    uint256 internal lastVerseId;
    uint256 internal lastAmountInUAsset;
    address internal lastUser;
    uint256 internal lastPreorderVerseId;
    uint256 internal lastPreorderAmount;
    address internal lastPreorderUser;

    constructor(address uAsset_) {
        uAsset = IERC20(uAsset_);
    }

    function genesis(uint256 verseId, uint256 amountInUAsset, address user) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset)) {
            revert GenesisTransferFailed();
        }
        lastVerseId = verseId;
        lastAmountInUAsset = amountInUAsset;
        lastUser = user;
    }

    function preorder(uint256 verseId, uint256 amountInUAsset, address user) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset)) {
            revert GenesisTransferFailed();
        }
        lastPreorderVerseId = verseId;
        lastPreorderAmount = amountInUAsset;
        lastPreorderUser = user;
    }

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(uAsset);
    }

    function snapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastVerseId, lastAmountInUAsset, lastUser);
    }

    function preorderSnapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastPreorderVerseId, lastPreorderAmount, lastPreorderUser);
    }
}

/**
 * @title MockGenesisPartialLauncher
 * @notice Mock genesis launcher that consumes only half of the approved uAsset.
 * @dev Partial mock: models a launcher that pulls exactly half of `amountInUAsset` (transferFrom)
 *      so the caller's full-consumption post-condition must fire. The preorder / getUAssetByVerseId
 *      members are inert stubs satisfying the widened interface; tests never exercise them here.
 *      Does not model the call record, full pulls, or any other genesis side effect.
 */
contract MockGenesisPartialLauncher is IMemeverseLauncher {
    IERC20 internal immutable uAsset;

    constructor(address uAsset_) {
        uAsset = IERC20(uAsset_);
    }

    function genesis(uint256, uint256 amountInUAsset, address) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset / 2)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
    }

    function preorder(uint256, uint256, address) external override {}

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(uAsset);
    }
}

/**
 * @title MockGenesisEmptyLauncher
 * @notice Mock genesis launcher that consumes none of the approved uAsset.
 * @dev Partial mock: models a launcher that leaves the approved uAsset untouched (no transferFrom).
 *      The preorder / getUAssetByVerseId members are inert stubs satisfying the widened interface.
 *      Does not model the call record or any other genesis side effect.
 */
contract MockGenesisEmptyLauncher is IMemeverseLauncher {
    function genesis(uint256, uint256, address) external override {}

    function preorder(uint256, uint256, address) external override {}

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(0);
    }
}

/**
 * @title MockGenesisTransferBackLauncher
 * @notice Mock genesis launcher that pulls the full approved uAsset and transfers part back.
 * @dev Partial mock: models the full-pull-then-return behavior (transferFrom of the full amount
 *      followed by a transfer of one tenth back to the caller). The preorder / getUAssetByVerseId
 *      members are inert stubs satisfying the widened interface; tests never exercise them here.
 *      Does not model the call record or any other genesis side effect.
 */
contract MockGenesisTransferBackLauncher is IMemeverseLauncher {
    IERC20 internal immutable uAsset;

    constructor(address uAsset_) {
        uAsset = IERC20(uAsset_);
    }

    function genesis(uint256, uint256 amountInUAsset, address) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
        if (!uAsset.transfer(msg.sender, amountInUAsset / 10)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
    }

    function preorder(uint256, uint256, address) external override {}

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(uAsset);
    }
}

/**
 * @title MockGenesisRevertingLauncher
 * @notice Mock genesis launcher whose genesis always reverts with a custom error.
 * @dev Partial mock: models a launcher-side failure only (genesis reverts before any uAsset
 *      movement). The preorder / getUAssetByVerseId members are inert stubs satisfying the widened
 *      interface. Does not model the call record, pulls, or any other genesis side effect.
 */
contract MockGenesisRevertingLauncher is IMemeverseLauncher {
    error GenesisLauncherReverted();

    function genesis(uint256, uint256, address) external pure override {
        revert GenesisLauncherReverted();
    }

    function preorder(uint256, uint256, address) external pure override {
        revert GenesisLauncherReverted();
    }

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(0);
    }
}

/**
 * @title MockPreorderRevertingLauncher
 * @notice Mock genesis launcher whose `genesis` fully pulls and records while `preorder` always
 *         reverts with a custom error.
 * @dev Partial mock: models the combined-entry atomicity seam — `genesis` keeps the full mock
 *      accounting (exact transferFrom pull plus the last-call record), then `preorder` reverts so
 *      the caller's transaction-level rollback must undo the already-recorded genesis leg. The
 *      `getUAssetByVerseId` binding read returns the wired uAsset. Does not model verse
 *      bookkeeping, preorder accounting, or any other launcher side effect.
 */
contract MockPreorderRevertingLauncher is IMemeverseLauncher {
    error PreorderLauncherReverted();

    IERC20 internal immutable uAsset;
    uint256 internal lastVerseId;
    uint256 internal lastAmountInUAsset;
    address internal lastUser;

    constructor(address uAsset_) {
        uAsset = IERC20(uAsset_);
    }

    function genesis(uint256 verseId, uint256 amountInUAsset, address user) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
        lastVerseId = verseId;
        lastAmountInUAsset = amountInUAsset;
        lastUser = user;
    }

    function preorder(uint256, uint256, address) external pure override {
        revert PreorderLauncherReverted();
    }

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(uAsset);
    }

    function snapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastVerseId, lastAmountInUAsset, lastUser);
    }
}

/**
 * @title MockPreorderPartialLauncher
 * @notice Mock genesis launcher whose `genesis` fully pulls and records while `preorder` consumes
 *         only half of the approved uAsset.
 * @dev Partial mock: models a preorder-side shortfall — `genesis` keeps the full mock accounting
 *      (exact transferFrom pull plus the last-call record) so a combined entry's genesis leg
 *      completes before the preorder leg fails, and `preorder` pulls exactly half so the caller's
 *      full-consumption post-condition must fire. The `getUAssetByVerseId` binding read returns the
 *      wired uAsset. Does not model verse bookkeeping or any other launcher side effect.
 */
contract MockPreorderPartialLauncher is IMemeverseLauncher {
    IERC20 internal immutable uAsset;
    uint256 internal lastGenesisVerseId;
    uint256 internal lastGenesisAmount;
    address internal lastGenesisUser;
    uint256 internal lastPreorderVerseId;
    uint256 internal lastPreorderAmount;
    address internal lastPreorderUser;

    constructor(address uAsset_) {
        uAsset = IERC20(uAsset_);
    }

    function genesis(uint256 verseId, uint256 amountInUAsset, address user) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
        lastGenesisVerseId = verseId;
        lastGenesisAmount = amountInUAsset;
        lastGenesisUser = user;
    }

    function preorder(uint256 verseId, uint256 amountInUAsset, address user) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset / 2)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
        lastPreorderVerseId = verseId;
        lastPreorderAmount = amountInUAsset;
        lastPreorderUser = user;
    }

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(uAsset);
    }

    function snapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastGenesisVerseId, lastGenesisAmount, lastGenesisUser);
    }

    function preorderSnapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastPreorderVerseId, lastPreorderAmount, lastPreorderUser);
    }
}

/**
 * @title MockPreorderEmptyLauncher
 * @notice Mock genesis launcher whose `genesis` fully pulls and records while `preorder` consumes
 *         none of the approved uAsset.
 * @dev Partial mock: models a preorder-side zero consumption — `genesis` keeps the full mock
 *      accounting (exact transferFrom pull plus the last-call record) so a combined entry's genesis
 *      leg completes before the preorder leg fails, and `preorder` records the call without any
 *      transferFrom. The `getUAssetByVerseId` binding read returns the wired uAsset. Does not
 *      model verse bookkeeping or any other launcher side effect.
 */
contract MockPreorderEmptyLauncher is IMemeverseLauncher {
    IERC20 internal immutable uAsset;
    uint256 internal lastGenesisVerseId;
    uint256 internal lastGenesisAmount;
    address internal lastGenesisUser;
    uint256 internal lastPreorderVerseId;
    uint256 internal lastPreorderAmount;
    address internal lastPreorderUser;

    constructor(address uAsset_) {
        uAsset = IERC20(uAsset_);
    }

    function genesis(uint256 verseId, uint256 amountInUAsset, address user) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
        lastGenesisVerseId = verseId;
        lastGenesisAmount = amountInUAsset;
        lastGenesisUser = user;
    }

    function preorder(uint256 verseId, uint256 amountInUAsset, address user) external override {
        lastPreorderVerseId = verseId;
        lastPreorderAmount = amountInUAsset;
        lastPreorderUser = user;
    }

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(uAsset);
    }

    function snapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastGenesisVerseId, lastGenesisAmount, lastGenesisUser);
    }

    function preorderSnapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastPreorderVerseId, lastPreorderAmount, lastPreorderUser);
    }
}

/**
 * @title MockPreorderTransferBackLauncher
 * @notice Mock genesis launcher whose `genesis` fully pulls and records while `preorder` pulls the
 *         full approved uAsset and transfers part of it back.
 * @dev Partial mock: models a preorder-side transfer-back — `genesis` keeps the full mock
 *      accounting (exact transferFrom pull plus the last-call record) so a combined entry's genesis
 *      leg completes before the preorder leg fails, and `preorder` performs the full pull followed
 *      by a transfer of one tenth back to the caller. The `getUAssetByVerseId` binding read returns
 *      the wired uAsset. Does not model verse bookkeeping or any other launcher side effect.
 */
contract MockPreorderTransferBackLauncher is IMemeverseLauncher {
    IERC20 internal immutable uAsset;
    uint256 internal lastGenesisVerseId;
    uint256 internal lastGenesisAmount;
    address internal lastGenesisUser;
    uint256 internal lastPreorderVerseId;
    uint256 internal lastPreorderAmount;
    address internal lastPreorderUser;

    constructor(address uAsset_) {
        uAsset = IERC20(uAsset_);
    }

    function genesis(uint256 verseId, uint256 amountInUAsset, address user) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
        lastGenesisVerseId = verseId;
        lastGenesisAmount = amountInUAsset;
        lastGenesisUser = user;
    }

    function preorder(uint256 verseId, uint256 amountInUAsset, address user) external override {
        if (!uAsset.transferFrom(msg.sender, address(this), amountInUAsset)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
        if (!uAsset.transfer(msg.sender, amountInUAsset / 10)) {
            revert MockGenesisLauncher.GenesisTransferFailed();
        }
        lastPreorderVerseId = verseId;
        lastPreorderAmount = amountInUAsset;
        lastPreorderUser = user;
    }

    function getUAssetByVerseId(uint256) external view override returns (address) {
        return address(uAsset);
    }

    function snapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastGenesisVerseId, lastGenesisAmount, lastGenesisUser);
    }

    function preorderSnapshot() external view returns (uint256 verseId, uint256 amountInUAsset, address user) {
        return (lastPreorderVerseId, lastPreorderAmount, lastPreorderUser);
    }
}

/**
 * @title MockPOLend
 * @notice Mock POLend leveraged-genesis market: quotes borrowed debt at a fixed rate and pulls
 *         the interest from the payer.
 * @dev Partial mock: models only the POLend seams the router's leveraged-genesis entries depend
 *      on — the marketUAsset binding read, the exact interest pull via transferFrom, the
 *      user-keyed interest ledger, the last-call interest record (interestSnapshot), the
 *      borrowedAmount quote at a fixed rate, and the router-restricted Credit pull from the
 *      credited user. The uAsset-interest pull carries a half-pull failure-injection switch. Does
 *      not model market states, debt caps, or settlement.
 */
contract MockPOLend is IPOLendGenesis {
    using Math for uint256;

    address public immutable uAsset;
    uint256 public immutable interestRate;
    // Failure-injection switch: pull only half the interest so the caller's
    // full-consumption post-condition fires.
    bool public pullHalf;

    mapping(uint256 => address) public marketUAsset;
    mapping(uint256 => mapping(address => uint256)) public leveragedInterestPaid;
    address public lastPayer;
    address public lastUser;
    // Last-call record of the uAsset interest leg, mirroring the credit face's snapshot seam.
    uint256 internal lastInterestVerseId;
    uint256 internal lastInterestAmount;
    address internal lastInterestUser;

    address internal creditToken_;
    uint256 internal lastCreditVerseId;
    uint256 internal lastCreditAmount;
    address internal lastCreditUser;
    address internal lastCreditCaller;
    address internal trustedCreditRouter;
    address internal configuredLauncher;

    constructor(address uAsset_, uint256 interestRate_) {
        uAsset = uAsset_;
        interestRate = interestRate_;
    }

    function setMarketUAsset(uint256 verseId, address uAsset_) external {
        marketUAsset[verseId] = uAsset_;
    }

    function setPullHalf() external {
        pullHalf = true;
    }

    function setCreditToken(address creditToken__) external {
        creditToken_ = creditToken__;
    }

    function setCreditRouter(address router_) external {
        trustedCreditRouter = router_;
    }

    function setLauncher(address launcher_) external {
        configuredLauncher = launcher_;
    }

    function creditRouter() external view returns (address) {
        return trustedCreditRouter;
    }

    function launcher() external view returns (address) {
        return configuredLauncher;
    }

    function leveragedGenesis(uint256 verseId, uint256 interestAmount, address user)
        external
        returns (uint256 borrowedAmount)
    {
        require(interestAmount != 0 && user != address(0), "zero input");
        borrowedAmount = interestAmount.mulDiv(1e18, interestRate);
        leveragedInterestPaid[verseId][user] += interestAmount;
        (lastPayer, lastUser) = (msg.sender, user);
        lastInterestVerseId = verseId;
        lastInterestAmount = interestAmount;
        lastInterestUser = user;
        IERC20(uAsset).transferFrom(msg.sender, address(this), pullHalf ? interestAmount / 2 : interestAmount);
    }

    function interestSnapshot() external view returns (uint256, uint256, address) {
        return (lastInterestVerseId, lastInterestAmount, lastInterestUser);
    }

    function creditSnapshot() external view returns (uint256, uint256, address) {
        return (lastCreditVerseId, lastCreditAmount, lastCreditUser);
    }

    function creditCallerSnapshot() external view returns (address) {
        return lastCreditCaller;
    }

    function leveragedGenesisWithCreditFor(uint256 verseId, uint256 creditAmount, address user)
        external
        returns (uint256 borrowedAmount)
    {
        require(trustedCreditRouter != address(0) && msg.sender == trustedCreditRouter, "untrusted credit router");
        require(creditAmount != 0 && user != address(0), "zero input");
        require(IERC20(creditToken_).transferFrom(user, address(this), creditAmount), "credit pull failed");
        lastCreditCaller = msg.sender;
        lastCreditVerseId = verseId;
        lastCreditAmount = creditAmount;
        lastCreditUser = user;
        borrowedAmount = creditAmount.mulDiv(1e18, interestRate);
    }
}
