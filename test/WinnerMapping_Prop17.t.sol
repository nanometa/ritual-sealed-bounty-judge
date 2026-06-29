// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title WinnerMappingProp17Test
/// @notice Property-based test that a finalized winner index maps deterministically to its participant.
// Feature: privacy-preserving-bounty-judge, Property 17: Winner index maps deterministically to its participant
contract WinnerMappingProp17Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 17: For a judged bounty with n eligible answers and any winnerIndex in
    ///         [0, n-1], `finalizeWinner` records the participant stored at
    ///         `eligibleAnswers[bountyId][winnerIndex]`.
    ///
    /// The test fuzzes the eligible set size n in [1, 8] and a winnerIndex in [0, n-1]. It creates a
    /// bounty as the owner, has n distinct participants each commit + reveal a genuine answer (so all
    /// n become eligible), warps into Judging_Phase, has the owner call `judgeAll`, and then has the
    /// owner call `finalizeWinner(winnerIndex)`. It asserts `getWinner` returns recorded == true, the
    /// recorded winnerIndex matches the requested index, and the recorded winner equals the
    /// participant stored at that canonical eligible-answer index (via `eligibleAnswerAt`).
    ///
    /// **Validates: Requirements 6.1**
    function testFuzz_winnerIndexMapsToParticipant(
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

        // Fuzz the eligible set size n in [1, 8] and a winner index in [0, n-1].
        uint256 n = uint256(bound(nRaw, 1, 8));
        uint256 winnerIndex = bound(winnerIndexRaw, 0, n - 1);

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        address owner = address(0xB0B);

        // ----- Submission_Phase: owner creates the bounty -----
        vm.warp(creationTime);
        vm.prank(owner);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // n distinct participants each commit a genuine answer.
        for (uint256 i = 0; i < n; i++) {
            address participant = _participantFor(i, bountyId);
            string memory answer = _answerFor(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));
            bytes32 commitment = keccak256(abi.encodePacked(answer, salt, participant, bountyId));

            vm.prank(participant);
            judge.submitCommitment(bountyId, commitment);
        }

        // ----- Reveal_Phase: every participant reveals genuinely so all n become eligible -----
        vm.warp(submissionDeadline + 1);
        for (uint256 i = 0; i < n; i++) {
            address participant = _participantFor(i, bountyId);
            string memory answer = _answerFor(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));

            vm.prank(participant);
            judge.revealAnswer(bountyId, answer, salt);
        }

        // The full eligible set of size n is recorded; the fuzzed index is in range.
        assertEq(judge.eligibleAnswerCount(bountyId), n, "unexpected eligible answer count");
        assertLt(winnerIndex, n, "winner index out of range");

        // ----- Judging_Phase: owner judges then finalizes the chosen winner -----
        vm.warp(revealDeadline + 1);
        vm.prank(owner);
        judge.judgeAll(bountyId, llmInput);

        // Capture the participant stored at the canonical eligible-answer index before finalizing.
        (address expectedParticipant, ) = judge.eligibleAnswerAt(bountyId, winnerIndex);

        vm.prank(owner);
        judge.finalizeWinner(bountyId, winnerIndex);

        // ----- The winner index maps deterministically to the stored participant -----
        (bool recorded, uint256 recordedIndex, address recordedWinner) = judge.getWinner(bountyId);

        assertTrue(recorded, "winner not recorded");
        assertEq(recordedIndex, winnerIndex, "recorded winner index mismatch");
        assertEq(recordedWinner, expectedParticipant, "winner does not match eligible-answer participant");
    }

    /// @dev Deterministic distinct participant address for index `i` on a given bounty.
    function _participantFor(uint256 i, uint256 bountyId) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked("participant", i, bountyId)))));
    }

    /// @dev Produce a distinct, valid (1..4096 byte) answer for participant index `i`. Since n is
    ///      bounded to [1, 8], a single ASCII digit suffix yields distinct answers per index.
    function _answerFor(uint256 i) internal pure returns (string memory) {
        return string(abi.encodePacked("answer-", bytes1(uint8(48 + i))));
    }
}
