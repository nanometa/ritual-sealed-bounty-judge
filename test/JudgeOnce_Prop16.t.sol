// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title JudgeOnceProp16Test
/// @notice Property-based test for judge-once enforcement.
// Feature: privacy-preserving-bounty-judge, Property 16: Judging happens at most once
contract JudgeOnceProp16Test is Test {
    BountyJudge internal judge;

    // Mirror of the contract event so we can match it against recorded logs.
    event Judged(uint256 indexed bountyId, uint256 candidateWinnerIndex);

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 16: For any bounty that already has a recorded judging result, a
    ///         subsequent `judgeAll` reverts with AlreadyJudged and leaves the existing judging
    ///         result unchanged. The first judging emits exactly one Judged event recording the
    ///         candidate index; every later judging attempt reverts and emits nothing, so the
    ///         recorded result cannot change.
    ///
    /// **Validates: Requirements 5.7**
    function testFuzz_judgingHappensAtMostOnce(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        bytes calldata rawAnswer,
        bytes32 salt,
        address participant,
        bytes calldata firstLlmInput,
        bytes calldata secondLlmInput,
        bytes calldata thirdLlmInput
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Build a valid answer whose UTF-8 byte length is constrained to [1, 4096].
        string memory answer = _buildAnswer(rawAnswer);

        // Create the bounty as owner (address(this)) during Submission_Phase.
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // A single participant commits genuinely during Submission_Phase.
        bytes32 commitment = keccak256(abi.encodePacked(answer, salt, participant, bountyId));
        vm.prank(participant);
        judge.submitCommitment(bountyId, commitment);

        // Warp into Reveal_Phase and reveal the genuine answer so there is >= 1 eligible answer.
        vm.warp(submissionDeadline + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty not in Reveal phase"
        );
        vm.prank(participant);
        judge.revealAnswer(bountyId, answer, salt);
        assertEq(judge.eligibleAnswerCount(bountyId), 1, "expected exactly one eligible answer");

        // Warp into Judging_Phase.
        vm.warp(revealDeadline + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "bounty not in Judging phase"
        );

        // First judging by the owner succeeds. Capture the recorded candidate from the Judged
        // event via vm.recordLogs (this is the only on-chain observable of the judging result).
        vm.recordLogs();
        judge.judgeAll(bountyId, firstLlmInput);
        uint256 recordedCandidate = _readSingleJudgedCandidate(bountyId);

        // The candidate must be in range [0, count-1]; with one eligible answer it is exactly 0.
        assertLt(recordedCandidate, judge.eligibleAnswerCount(bountyId), "candidate out of range");

        // A second judgeAll with a different (fuzzed) llmInput reverts with AlreadyJudged and
        // records nothing: no Judged event is emitted, so the recorded result is unchanged.
        vm.recordLogs();
        vm.expectRevert(BountyJudge.AlreadyJudged.selector);
        judge.judgeAll(bountyId, secondLlmInput);
        assertEq(_countJudgedEvents(bountyId), 0, "second judgeAll must emit no Judged event");

        // The revert is consistent: a third attempt likewise reverts with AlreadyJudged.
        vm.recordLogs();
        vm.expectRevert(BountyJudge.AlreadyJudged.selector);
        judge.judgeAll(bountyId, thirdLlmInput);
        assertEq(_countJudgedEvents(bountyId), 0, "third judgeAll must emit no Judged event");

        // The bounty remains in Judging_Phase (no winner recorded), confirming the failed repeat
        // judging calls did not advance or mutate lifecycle state.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "bounty phase changed after repeated judging attempts"
        );
    }

    /// @notice Read the candidate index from exactly one recorded Judged event for `bountyId`.
    function _readSingleJudgedCandidate(uint256 bountyId) internal returns (uint256 candidate) {
        Vm.Log[] memory entries = vm.getRecordedLogs();
        bytes32 sig = keccak256("Judged(uint256,uint256)");
        bool found;
        for (uint256 i = 0; i < entries.length; i++) {
            if (
                entries[i].topics.length == 2 &&
                entries[i].topics[0] == sig &&
                uint256(entries[i].topics[1]) == bountyId
            ) {
                assertFalse(found, "more than one Judged event from a single judgeAll");
                candidate = abi.decode(entries[i].data, (uint256));
                found = true;
            }
        }
        assertTrue(found, "first judgeAll did not emit a Judged event");
    }

    /// @notice Count Judged events recorded for `bountyId` in the current recorded-log window.
    function _countJudgedEvents(uint256 bountyId) internal returns (uint256 count) {
        Vm.Log[] memory entries = vm.getRecordedLogs();
        bytes32 sig = keccak256("Judged(uint256,uint256)");
        for (uint256 i = 0; i < entries.length; i++) {
            if (
                entries[i].topics.length == 2 &&
                entries[i].topics[0] == sig &&
                uint256(entries[i].topics[1]) == bountyId
            ) {
                count++;
            }
        }
    }

    /// @notice Construct a valid answer of byte length in [1, 4096] from fuzzed bytes, always
    ///         including a guaranteed non-empty prefix so the length lower bound holds.
    function _buildAnswer(bytes calldata rawAnswer) internal pure returns (string memory) {
        // A small fixed multibyte UTF-8 prefix: U+2713 (✓, 3 bytes) => non-empty by construction.
        bytes memory prefix = hex"e29c93";

        uint256 maxFuzz = 4096 - prefix.length;
        uint256 take = rawAnswer.length;
        if (take > maxFuzz) {
            take = maxFuzz;
        }

        bytes memory combined = new bytes(prefix.length + take);
        for (uint256 i = 0; i < prefix.length; i++) {
            combined[i] = prefix[i];
        }
        for (uint256 j = 0; j < take; j++) {
            combined[prefix.length + j] = rawAnswer[j];
        }
        return string(combined);
    }
}
