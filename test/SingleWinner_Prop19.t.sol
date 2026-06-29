// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title SingleWinnerProp19Test
/// @notice Property-based test for the single-winner invariant.
// Feature: privacy-preserving-bounty-judge, Property 19: At most one winner is ever recorded (single-winner invariant)
contract SingleWinnerProp19Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 19: For any bounty that already has a recorded winner, a subsequent
    ///         `finalizeWinner` call reverts with AlreadyFinalized and preserves the existing
    ///         winner and winnerIndex unchanged. After the first finalize the bounty is terminal
    ///         (Finalization phase); a second finalize is gated by the `winnerRecorded` flag and
    ///         must surface AlreadyFinalized without mutating the recorded result.
    ///
    /// **Validates: Requirements 6.5**
    function testFuzz_atMostOneWinnerIsEverRecorded(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        uint8 nRaw,
        uint256 firstIndexRaw,
        uint256 secondIndexRaw,
        bytes calldata llmInput,
        bytes32 saltSeed
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Number of participants in [1, 8], and the first (valid) winner index in [0, n-1].
        uint256 n = bound(uint256(nRaw), 1, 8);
        uint256 firstIndex = bound(firstIndexRaw, 0, n - 1);

        // Create the bounty as owner (address(this)) during Submission_Phase.
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // n distinct participants commit during Submission_Phase.
        for (uint256 i = 0; i < n; i++) {
            address participant = _participant(i);
            string memory answer = _answer(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));
            bytes32 commitment = keccak256(abi.encodePacked(answer, salt, participant, bountyId));
            vm.prank(participant);
            judge.submitCommitment(bountyId, commitment);
        }

        // Warp into Reveal_Phase and have every participant reveal, producing n eligible answers
        // in commitment order (index i == participant i).
        vm.warp(submissionDeadline + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty not in Reveal phase"
        );
        for (uint256 i = 0; i < n; i++) {
            address participant = _participant(i);
            string memory answer = _answer(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));
            vm.prank(participant);
            judge.revealAnswer(bountyId, answer, salt);
        }
        assertEq(judge.eligibleAnswerCount(bountyId), n, "unexpected eligible answer count");

        // Warp into Judging_Phase and judge the full eligible set.
        vm.warp(revealDeadline + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "bounty not in Judging phase"
        );
        judge.judgeAll(bountyId, llmInput);

        // Owner finalizes with the first (valid, in-range) index. This records the winner.
        judge.finalizeWinner(bountyId, firstIndex);

        // Capture the recorded winner state immediately after the first (successful) finalize.
        (bool recorded0, uint256 winnerIndex0, address winner0) = judge.getWinner(bountyId);
        assertTrue(recorded0, "first finalize did not record a winner");
        assertEq(winnerIndex0, firstIndex, "recorded winnerIndex mismatch");
        assertEq(winner0, _participant(firstIndex), "recorded winner mismatch");

        // The bounty is now terminal: Finalization phase for all subsequent reads.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Finalization),
            "bounty not in Finalization phase after first finalize"
        );

        // A second finalizeWinner with ANY fuzzed index must revert AlreadyFinalized. The
        // winnerRecorded flag is checked before the index-range guard, so even an out-of-range
        // index surfaces AlreadyFinalized rather than WinnerIndexOutOfRange.
        vm.expectRevert(BountyJudge.AlreadyFinalized.selector);
        judge.finalizeWinner(bountyId, secondIndexRaw);

        // The recorded winner and winnerIndex are unchanged by the failed second finalize.
        (bool recorded1, uint256 winnerIndex1, address winner1) = judge.getWinner(bountyId);
        assertEq(recorded1, recorded0, "recorded flag changed after rejected finalize");
        assertEq(winnerIndex1, winnerIndex0, "winnerIndex changed after rejected finalize");
        assertEq(winner1, winner0, "winner changed after rejected finalize");
    }

    /// @notice Deterministic distinct participant address for slot `i` (non-zero).
    function _participant(uint256 i) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked("participant", i)))));
    }

    /// @notice Deterministic non-empty answer for slot `i` (byte length within [1, 4096]).
    function _answer(uint256 i) internal pure returns (string memory) {
        return string(abi.encodePacked("answer-", vm.toString(i)));
    }
}
