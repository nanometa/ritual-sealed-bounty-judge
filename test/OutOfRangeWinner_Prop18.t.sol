// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title OutOfRangeWinnerProp18Test
/// @notice Property-based test that an out-of-range winner index is rejected and records no winner.
// Feature: privacy-preserving-bounty-judge, Property 18: Out-of-range winner index is rejected
contract OutOfRangeWinnerProp18Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 18: For any judged bounty with n eligible answers and any winnerIndex >= n,
    ///         `finalizeWinner` reverts with WinnerIndexOutOfRange and records no Winner.
    ///
    /// The test fuzzes the eligible set size n in [1, 8], creates a bounty as the owner, has n
    /// distinct participants each commit + reveal a genuine answer (so all n become eligible),
    /// warps into Judging_Phase, has the owner call `judgeAll`, then has the owner call
    /// `finalizeWinner` with a fuzzed winnerIndex bound to [n, large]. The call must revert with
    /// WinnerIndexOutOfRange, and `getWinner` must report recorded == false.
    ///
    /// **Validates: Requirements 6.3**
    function testFuzz_outOfRangeWinnerIndexRejected(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        uint8 nRaw,
        uint256 winnerIndexRaw,
        bytes calldata llmInput,
        bytes32 saltSeed
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        // Fuzz the eligible set size n in [1, 8].
        uint256 n = uint256(bound(nRaw, 1, 8));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        address owner = address(0xB0B);

        // ----- Submission_Phase: owner creates the bounty -----
        vm.warp(creationTime);
        vm.prank(owner);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // n distinct participants each commit a genuine answer.
        for (uint256 i = 0; i < n; i++) {
            address participant = address(uint160(uint256(keccak256(abi.encodePacked("participant", i, bountyId)))));
            string memory answer = _answerFor(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));
            bytes32 commitment = keccak256(abi.encodePacked(answer, salt, participant, bountyId));

            vm.prank(participant);
            judge.submitCommitment(bountyId, commitment);
        }

        // ----- Reveal_Phase: every participant reveals genuinely so all n become eligible -----
        vm.warp(submissionDeadline + 1);
        for (uint256 i = 0; i < n; i++) {
            address participant = address(uint160(uint256(keccak256(abi.encodePacked("participant", i, bountyId)))));
            string memory answer = _answerFor(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));

            vm.prank(participant);
            judge.revealAnswer(bountyId, answer, salt);
        }

        // The full eligible set of size n is recorded.
        assertEq(judge.eligibleAnswerCount(bountyId), n, "unexpected eligible answer count");

        // ----- Judging_Phase: owner judges the entire eligible set -----
        vm.warp(revealDeadline + 1);
        vm.prank(owner);
        judge.judgeAll(bountyId, llmInput);

        // Bound the fuzzed winnerIndex to the out-of-range band [n, large].
        uint256 winnerIndex = bound(winnerIndexRaw, n, type(uint256).max);
        assertGe(winnerIndex, n, "winnerIndex must be out of range");

        // ----- Finalization: an out-of-range winnerIndex must be rejected (Req 6.3) -----
        vm.prank(owner);
        vm.expectRevert(BountyJudge.WinnerIndexOutOfRange.selector);
        judge.finalizeWinner(bountyId, winnerIndex);

        // No Winner is recorded as a result of the rejected call.
        (bool recorded,,) = judge.getWinner(bountyId);
        assertFalse(recorded, "winner must not be recorded after out-of-range finalize");
    }

    /// @dev Produce a distinct, valid (1..4096 byte) answer for participant index `i`. Since n is
    ///      bounded to [1, 8], a single ASCII digit suffix yields distinct answers per index.
    function _answerFor(uint256 i) internal pure returns (string memory) {
        return string(abi.encodePacked("answer-", bytes1(uint8(48 + i))));
    }
}
