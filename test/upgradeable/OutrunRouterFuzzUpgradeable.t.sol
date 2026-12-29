// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.38;

import {Test} from "forge-std/Test.sol";

import {OutrunRouter} from "../../src/router/OutrunRouter.sol";
import {IOutrunRouter} from "../../src/router/interfaces/IOutrunRouter.sol";
import {OutrunStakingPositionUpgradeable} from "../../src/position/OutrunStakingPositionUpgradeable.sol";
import {OutrunPSMUpgradeable} from "../../src/psm/OutrunPSMUpgradeable.sol";
import {IPSM} from "../../src/psm/interfaces/IPSM.sol";
import {ProxyTestHelper} from "./helpers/ProxyTestHelper.sol";
import {SPTestDefaults} from "./helpers/SPTestDefaults.sol";
import {MockGenesisLauncher, MockPOLend} from "./mocks/LauncherMocks.sol";
import {RouterMockSY, RouterMockERC20, RouterMockUAsset} from "./mocks/RouterMocks.sol";

/**
 * @title OutrunRouterFuzzTest
 * @notice Router amount-sweep coverage: the CDP-gate genesis path (`genesisBySY`) mints at value
 *     parity over edge amounts (debt equals collateral at the mock rate, SP holds the staked SY,
 *     launcher consumes the full mint), and the PSM-gate genesis path (`genesisByPSM`)
 *     deterministically forwards the fee-adjusted face-value mint in full.
 *     Deterministic edges, registry reverts, and native-leg value contracts live in the
 *     OutrunRouterUpgradeable.t.sol suite; this file sweeps amount ranges. The combined
 *     entrypoint `genesisAndPreorder` is swept the same way: UAsset+UAsset legs must each credit the
 *     launcher in full with zero router residual, and the PSM preorder leg must book exactly its
 *     `quoteMint` output across reserve ranges. The leveraged-family combined entrypoint
 *     `leveragedGenesisAndPreorder` sweeps its minimal face (UAsset interest + UAsset preorder):
 *     POLend books/escrows exactly the swept interest and the launcher credits exactly the swept
 *     preorder, with zero router residual.
 */
contract OutrunRouterFuzzTest is Test {
    RouterMockERC20 internal underlying;
    RouterMockSY internal sy;
    RouterMockUAsset internal uAsset;
    OutrunStakingPositionUpgradeable internal position;
    OutrunPSMUpgradeable internal psm;
    OutrunRouter internal router;
    MockGenesisLauncher internal launcher;

    address internal owner = address(0xA11CE);
    address internal treasury = address(0xFEE);
    address internal user = address(0xB0B);

    uint256 internal constant VERSE_ID = 42;

    function setUp() external {
        underlying = new RouterMockERC20("Mock Asset", "mAST");
        sy = new RouterMockSY(address(underlying));
        uAsset = new RouterMockUAsset();
        launcher = new MockGenesisLauncher(address(uAsset));

        position = OutrunStakingPositionUpgradeable(
            ProxyTestHelper.deploy(
                address(new OutrunStakingPositionUpgradeable()),
                SPTestDefaults.spInitCall(owner, address(sy), address(uAsset), treasury)
            )
        );
        router = new OutrunRouter(owner, address(launcher));

        vm.prank(owner);
        router.setTrustedSY(address(sy), true);
        vm.prank(owner);
        router.setTrustedSP(address(position), address(sy));

        // PSM-gate wiring: this test contract owns the mock uAsset, so it registers the single-reserve
        // PSM as the family's reserve minter; the max stock cap keeps the fuzz range open and fees stay zero.
        psm = OutrunPSMUpgradeable(
            ProxyTestHelper.deploy(
                address(new OutrunPSMUpgradeable()),
                abi.encodeCall(
                    OutrunPSMUpgradeable.initialize,
                    (address(uAsset), address(underlying), owner, makeAddr("psmFeeRecipient"), type(uint256).max, 0, 0)
                )
            )
        );
        uAsset.setReserveMinter(address(psm), true);
        vm.prank(owner);
        router.setPsmForUAsset(address(uAsset), address(underlying), address(psm));

        uAsset.setMintingCap(address(position), type(uint128).max);
        // Combined-entrypoint fuzzers fund the UAsset legs user-side: the mock's `mint` is gated on
        // the caller's own cap entry, so this test contract (the mock's owner) needs an open face.
        uAsset.setMintingCap(address(this), type(uint128).max);
        // Path B (CDP gate) is a thin forward into `SP.stakeForGenesis`: wire the same
        // full-consumption mock launcher as the SP's genesis target so parity holds.
        vm.prank(owner);
        position.setGenesisLauncher(address(launcher));

        underlying.mint(user, 1_000_000e18);
        sy.mintShares(user, 1_000_000e18);
        vm.startPrank(user);
        underlying.approve(address(router), type(uint256).max);
        sy.approve(address(router), type(uint256).max);
        vm.stopPrank();
    }

    /// @notice The CDP-gate genesis path mints debt at value parity and leaves the SP holding the
    ///         staked SY while the launcher consumes the full mint (identity mock rate) across
    ///         edge amounts.
    function test_GenesisBySYMintsAtValueParity() external {
        uint256[4] memory amounts = [uint256(2e18), 10e18, 100e18, 1000e18];
        for (uint256 i = 0; i < amounts.length; ++i) {
            uint256 snapshot = vm.snapshotState();
            _assertGenesisBySYMintsAtValueParity(amounts[i]);
            require(vm.revertToState(snapshot), "revert to snapshot");
        }
    }

    function _assertGenesisBySYMintsAtValueParity(uint256 syAmount) internal {
        vm.prank(user);
        router.genesisBySY(address(position), syAmount, VERSE_ID, user, syAmount);

        (address positionOwner, uint256 syStaked, uint256 principalDebt,,) = position.positions(1);
        assertEq(positionOwner, user, "genesisUser owns the position");
        assertEq(principalDebt, syAmount, "debt must equal collateral at value parity");
        assertEq(uAsset.balanceOf(address(launcher)), syAmount, "launcher consumed the full mint");
        assertEq(syStaked, syAmount, "identity mock rate stakes 1:1");
        assertEq(sy.balanceOf(address(position)), syAmount, "SP holds the staked SY");
        assertEq(sy.balanceOf(address(router)), 0, "router kept residual SY");
    }

    /// @notice The PSM-gate genesis path conserves the reserve and forwards the full deterministic
    ///         fee-adjusted mint across input ranges: quoteMint == executed output, the caller pays
    ///         exactly `amountIn`, the PSM holds the reserve, and the launcher receives everything
    ///         minted.
    function testFuzz_GenesisByPSMForwardsFullDeterministicMint(uint256 amountIn) external {
        // Upper bound stays below the caller's 1e24 fixture balance.
        amountIn = bound(amountIn, 1e6, 1e23);
        vm.prank(owner);
        psm.setFees(1e16, 0); // 1% mint fee so fee rounding is exercised across amounts.
        uint256 expectedOut = IPSM(address(psm)).quoteMint(amountIn);
        uint256 userUnderlyingBefore = underlying.balanceOf(user);

        vm.prank(user);
        router.genesisByPSM(address(uAsset), address(underlying), amountIn, VERSE_ID, user);

        assertEq(underlying.balanceOf(user), userUnderlyingBefore - amountIn, "caller did not pay the full reserve");
        assertEq(underlying.balanceOf(address(psm)), amountIn, "PSM holds the taken reserve");
        assertEq(IPSM(address(psm)).netUAssetMinted(), expectedOut, "PSM net minted ledger");
        assertEq(uAsset.balanceOf(address(launcher)), expectedOut, "launcher holds the full minted uAsset");
        (, uint256 lastAmount,) = launcher.snapshot();
        assertEq(lastAmount, expectedOut, "launcher received the minted amount");
        assertEq(uAsset.balanceOf(address(router)), 0, "router kept residual uAsset");
        assertEq(uAsset.allowance(address(router), address(launcher)), 0, "launcher allowance not cleared");
        assertEq(underlying.allowance(address(router), address(psm)), 0, "PSM reserve allowance not cleared");
    }

    /// @notice Combined UAsset+UAsset amount sweep: each leg books its full amount, zero router residual.
    function testFuzz_CombinedUAssetGenesisAndPreorderAmounts(uint96 genesisAmount, uint96 preorderAmount) external {
        genesisAmount = uint96(bound(genesisAmount, 1, 1e24));
        preorderAmount = uint96(bound(preorderAmount, 1, 1e24));
        uAsset.mint(user, uint256(genesisAmount) + preorderAmount);
        vm.startPrank(user);
        uAsset.approve(address(router), type(uint256).max);
        router.genesisAndPreorder(VERSE_ID, _fundUAsset(genesisAmount), _fundUAsset(preorderAmount), user);
        vm.stopPrank();
        assertEq(uAsset.balanceOf(address(launcher)), uint256(genesisAmount) + preorderAmount, "both legs credited");
        assertEq(uAsset.balanceOf(address(router)), 0, "no uAsset residual on router");
    }

    /// @notice Combined PSM preorder fee-math sweep: across reserve ranges the booked preorder
    ///         amount always equals quoteMint under a non-zero PSM mint fee.
    function testFuzz_CombinedPsmPreorderFeeMath(uint96 reserveIn) external {
        // Lower bound keeps the 1% fee output non-zero (PSM mint rejects a zero output);
        // upper bound stays at the caller's 1e24 underlying fixture balance.
        reserveIn = uint96(bound(reserveIn, 1e4, 1e24));
        vm.prank(owner);
        psm.setFees(1e16, 0); // 1% mint fee so fee rounding is exercised across reserve amounts.
        uAsset.mint(user, 1e24);
        vm.startPrank(user);
        uAsset.approve(address(router), type(uint256).max);
        router.genesisAndPreorder(VERSE_ID, _fundUAsset(1e18), _fundPsm(address(underlying), reserveIn), user);
        vm.stopPrank();
        (, uint256 p,) = launcher.preorderSnapshot();
        assertEq(p, IPSM(address(psm)).quoteMint(reserveIn), "preorder booked the quoteMint output");
    }

    /// @notice Leveraged-family combined amount sweep (minimal surface: uAsset interest leg +
    ///         uAsset preorder leg): POLend's interest ledger and escrow and the launcher's preorder
    ///         ledger each book exactly the swept amount, with zero router residual.
    function testFuzz_CombinedLeveragedUAssetAndPreorderAmounts(uint96 interest, uint96 preorderAmount) external {
        interest = uint96(bound(interest, 1, 1e24));
        preorderAmount = uint96(bound(preorderAmount, 1, 1e24));
        // Per-test POLend wiring (the fuzz fixture keeps `router.polend()` pristine, mirroring the
        // combined suite's `_wirePolendFixture`): market bound to the family uAsset, no credit leg.
        MockPOLend polendMock = new MockPOLend(address(uAsset), 1e17);
        polendMock.setMarketUAsset(VERSE_ID, address(uAsset));
        vm.prank(owner);
        router.setPolend(address(polendMock));

        uAsset.mint(user, uint256(interest) + preorderAmount);
        vm.startPrank(user);
        uAsset.approve(address(router), type(uint256).max);
        router.leveragedGenesisAndPreorder(VERSE_ID, _fundUAsset(interest), _fundUAsset(preorderAmount), user);
        vm.stopPrank();

        (, uint256 lastInterest, address lastInterestUser) = polendMock.interestSnapshot();
        (, uint256 p, address preorderUser) = launcher.preorderSnapshot();
        assertEq(lastInterest, interest, "polend interest credited");
        assertEq(lastInterestUser, user, "interest user");
        assertEq(polendMock.leveragedInterestPaid(VERSE_ID, user), interest, "interest ledger keyed by user");
        assertEq(uAsset.balanceOf(address(polendMock)), interest, "interest escrowed in polend");
        assertEq(p, preorderAmount, "preorder credited");
        assertEq(preorderUser, user, "preorder user");
        assertEq(uAsset.balanceOf(address(launcher)), preorderAmount, "launcher holds the preorder pull");
        assertEq(uAsset.balanceOf(address(router)), 0, "no uAsset residual on router");
    }

    // --------------------------------------------------------------------------
    // FundInput helpers
    // --------------------------------------------------------------------------

    function _fundUAsset(uint256 amount) internal pure returns (IOutrunRouter.FundInput memory f) {
        f = IOutrunRouter.FundInput(IOutrunRouter.FundSource.UAsset, address(0), amount, address(0), 0, 0);
    }

    function _fundPsm(address reserve, uint256 amount) internal pure returns (IOutrunRouter.FundInput memory f) {
        f = IOutrunRouter.FundInput(IOutrunRouter.FundSource.Psm, reserve, amount, address(0), 0, 0);
    }
}
