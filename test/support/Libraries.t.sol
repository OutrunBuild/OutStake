// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.38;

import {Test} from "forge-std/Test.sol";
import {AaveAdapterLib} from "../../src/libraries/AaveAdapterLib.sol";
import {WadRayMath} from "../../src/libraries/WadRayMath.sol";
import {ArrayLib} from "../../src/libraries/ArrayLib.sol";
import {SYUtils} from "../../src/libraries/SYUtils.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {AaveAdapterLibHelper, MockGuarded, WadRayMathHelper} from "./mocks/LibraryMocks.sol";

// ============================================================================
// WadRayMath Tests
// ============================================================================

contract WadRayMathTest is Test {
    using WadRayMath for uint256;

    // Helper contract to test reverts through external calls
    WadRayMathHelper internal helper;

    function setUp() public {
        helper = new WadRayMathHelper();
    }

    function testRayDivReturnsCorrectResult() public {
        uint256 a = 6e27;
        uint256 b = 3e27;
        uint256 result = a.rayDiv(b);
        assertEq(result, 2e27);
    }

    function testRayDivRevertsOnZeroDivisor() public {
        vm.expectRevert(bytes(""));
        helper.rayDivZero(1e27);
    }

    function testRayDivRevertsOnOverflow() public {
        // a > (2^256 - 1 - b / 2) / RAY silently wraps in unchecked Yul, so the guard must revert.
        vm.expectRevert(bytes(""));
        helper.rayDivOverflow(type(uint256).max, 1e27);
    }

    function testRayDivPassesAtOverflowBoundary() public {
        // Largest a the guard allows: (2^256 - 1 - b / 2) / RAY. Since b == RAY, a * RAY is an
        // exact multiple of b and the half-up increment does not change the quotient; the result equals a exactly.
        uint256 b = 1e27;
        uint256 a = (type(uint256).max - b / 2) / b;
        assertEq(a.rayDiv(b), a);
    }
}

/// @notice Symbolic properties for the ray-domain division helper.
/// @dev Run with Halmos. The domain assumptions mirror the assembly overflow guard in `rayDiv`, so the
///      property covers every input the function accepts instead of only sampled examples.
contract WadRayMathFormal is Test {
    using WadRayMath for uint256;

    /// @notice Accepted inputs produce exactly the half-up rounded quotient of `a * RAY / b`.
    function check_RayDivMatchesHalfUpQuotient(uint256 a, uint256 b) external pure {
        vm.assume(b > 0);
        uint256 half = b / 2;
        uint256 maxNumerator = type(uint256).max - half;
        vm.assume(a <= maxNumerator / WadRayMath.RAY);

        uint256 result = WadRayMath.rayDiv(a, b);
        uint256 expected = (a * WadRayMath.RAY + half) / b;

        assertEq(result, expected, "rayDiv differs from the half-up quotient");
    }
}

// ============================================================================
// ArrayLib Tests
// ============================================================================

contract ArrayLibTest is Test {
    address internal constant A = address(0x1);
    address internal constant B = address(0x2);
    address internal constant C = address(0x3);

    function testCreateVariableCount() public {
        address[] memory result1 = ArrayLib.create(A);
        assertEq(result1.length, 1);
        assertEq(result1[0], A);

        address[] memory result2 = ArrayLib.create(A, B);
        assertEq(result2.length, 2);
        assertEq(result2[0], A);
        assertEq(result2[1], B);

        address[] memory result3 = ArrayLib.create(A, B, C);
        assertEq(result3.length, 3);
        assertEq(result3[0], A);
        assertEq(result3[1], B);
        assertEq(result3[2], C);
    }
}

// ============================================================================
// SYUtils Tests
// ============================================================================

contract SYUtilsTest is Test {
    using SYUtils for uint256;

    function testSyToAssetReturnsCorrectValue() public {
        // With rate 1:1 (1e18), 100 SY -> 100 asset
        uint256 exchangeRate = 1e18;
        uint256 syAmount = 100;
        uint256 result = SYUtils.syToAsset(exchangeRate, syAmount);
        assertEq(result, 100);
    }

    function testSyToAssetWithRate2x() public {
        // With rate 2e18, 200 SY -> 400 asset
        uint256 exchangeRate = 2e18;
        uint256 syAmount = 200;
        uint256 result = SYUtils.syToAsset(exchangeRate, syAmount);
        assertEq(result, 400);
    }

    function testSyToAssetRoundsDownOnDustAndRemainder() public {
        // 1 SY at rate 1e18-1 -> quotient just under 1. Rounds down to 0;
        // a ceiling rounding mode would give 1, so this pins the down direction.
        assertEq(SYUtils.syToAsset(1e18 - 1, 1), 0);
        // 1 SY at rate 1.5e18 -> quotient exactly 1.5. Rounds down to 1;
        // a ceiling rounding mode would give 2, so this pins the down direction.
        assertEq(SYUtils.syToAsset(1.5e18, 1), 1);
    }
}

// ============================================================================
// ReentrancyGuard Tests
// ============================================================================

contract ReentrancyGuardTest is Test {
    MockGuarded internal guarded;

    function setUp() public {
        guarded = new MockGuarded();
    }

    function testNonReentrantRevertsOnReentry() public {
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        guarded.tryReenter();
    }

    function testGuardResetsAfterFunctionReturns() public {
        // First call
        uint256 result1 = guarded.guardedAction();
        assertEq(result1, 42);
        // Second call should also succeed (guard properly resets)
        uint256 result2 = guarded.guardedAction();
        assertEq(result2, 42);
    }
}

// ============================================================================
// AaveAdapterLib Tests
// ============================================================================

contract AaveAdapterLibTest is Test {
    AaveAdapterLibHelper internal helper;

    function setUp() public {
        helper = new AaveAdapterLibHelper();
    }

    function testCalcSharesFromAssetHalfUpRoundsHalfUpAtExactHalf() public {
        // 3 assets at index 2e27 -> quotient exactly 1.5. Half-up rounds to 2;
        // a floor rounding mode would give 1, so this pins the half-up direction.
        uint256 result = AaveAdapterLib.calcSharesFromAssetHalfUp(3, 2e27);
        assertEq(result, 2);
    }

    function testCalcSharesFromAssetHalfUpRoundsDownBelowHalf() public {
        // 1 asset at index 3e27 -> quotient 1/3, below half. Half-up rounds to 0;
        // a ceiling rounding mode would give 1, so this pins the half-up direction.
        uint256 result = AaveAdapterLib.calcSharesFromAssetHalfUp(1, 3e27);
        assertEq(result, 0);
    }

    function testCalcSharesFromAssetHalfUpRoundsHalfUpAtHalfToEvenBoundary() public {
        // 5 assets at index 2e27 -> quotient exactly 2.5. Half-up rounds to 3;
        // a round-half-even (banker's) mode would give 2, so this pins the half-up direction.
        uint256 result = AaveAdapterLib.calcSharesFromAssetHalfUp(5, 2e27);
        assertEq(result, 3);
    }

    function testCalcSharesToAssetDownRoundsDownAtExactHalf() public {
        // 1 share at index 1.5e27 -> quotient exactly 1.5. Rounds down to 1;
        // a half-up rounding mode would give 2, so this pins the down direction.
        uint256 result = AaveAdapterLib.calcSharesToAssetDown(1, 1.5e27);
        assertEq(result, 1);
    }

    function test_RevertWhen_CalcSharesFromAssetHalfUpIndexIsZero() public {
        // A zero liquidity index means a broken/uninitialized reserve; the helper fails closed
        // with the decoded ZeroIndex selector instead of rayDiv's empty revert.
        // All three helpers carry this guard, so the same input fails closed on every path.
        vm.expectRevert(AaveAdapterLib.ZeroIndex.selector);
        helper.calcSharesFromAssetHalfUp(1 ether, 0);
    }

    function test_RevertWhen_CalcSharesToAssetDownIndexIsZero() public {
        // Same unified guard as the half-up helper: a zero liquidity index means a broken or
        // uninitialized reserve, so this path fails closed with the named ZeroIndex selector
        // instead of silently returning zero.
        vm.expectRevert(AaveAdapterLib.ZeroIndex.selector);
        helper.calcSharesToAssetDown(1 ether, 0);
    }

    function test_RevertWhen_CalcSharesFromAssetDownIndexIsZero() public {
        // Same unified guard as the other two helpers: a zero liquidity index fails closed with
        // the named ZeroIndex selector instead of a division-by-zero Panic.
        vm.expectRevert(AaveAdapterLib.ZeroIndex.selector);
        helper.calcSharesFromAssetDown(1 ether, 0);
    }
}
