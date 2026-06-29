// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title JudgeInRangeProp14Test
/// @notice Property-based test that judging records an in-range candidate over the full eligible set.
// Feature: privacy-preserving-bounty-judge, Property 14: Judging records an in-range candidate over the full eligible set
contract JudgeInRangeProp14Test is Test {
    BountyJudge internal judge;

    // Mirror of the contract event so we can assert it via vm.expectEmit.
    event Judged(uint256 indexed bountyId, uint256 candidateWinnerIndex);

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 14: For any bounty in Judging_Phase with n >= 1 eligible answers, an owner
    ///         call to `judgeAll` marks the bounty judged and records a `candidateWinnerIndex` in
    ///         [0, n-1], evaluating the entire eligible set in a single operation.
    ///
    /// The test fuzzes the eligible set size n in [1, 8], creates a bounty as the owner, has n
    /// distinct participants each commit + reveal a genuine answer (so all n become eligible),
    /// warps into Judging_Phase, and has the owner call `judgeAll` with a fuzzed `llmInput`. The
    /// contract derives candidateWinnerIndex = uint256(keccak256(llmInput)) % count, which is always
    /// in [0, n-1]; we assert this via vm.expectEmit on Judged(bountyId, expected) and additionally
    /// check the recorded index is < eligibleAnswerCount and that the bounty advances to Judging
    /// (judged set, not yet finalized).
    ///
    /// **Validates: Requirements 5.1, 5.2, 5.3**
    function testFuzz_judgeRecordsInRangeCandidate(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        uint8 nRaw,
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
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty not in Reveal phase"
        );

        for (uint256 i = 0; i < n; i++) {
            address participant = address(uint160(uint256(keccak256(abi.encodePacked("participant", i, bountyId)))));
            string memory answer = _answerFor(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));

            vm.prank(participant);
            judge.revealAnswer(bountyId, answer, salt);
        }

        // The full eligible set of size n is recorded.
        assertEq(judge.eligibleAnswerCount(bountyId), n, "unexpected eligible answer count");

        // ----- Judging_Phase: owner judges the entire eligible set in one operation -----
        vm.warp(revealDeadline + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "bounty not in Judging phase"
        );

        // The candidate winner index is derived deterministically over the full eligible set and
        // is therefore always in [0, n-1].
        uint256 expectedIndex = uint256(keccak256(llmInput)) % n;
        assertLt(expectedIndex, n, "expected index out of range");

        // A single judgeAll call covers the entire eligible set and emits Judged with the in-range
        // candidate index (Req 5.1, 5.2, 5.3).
        vm.expectEmit(true, false, false, true);
        emit Judged(bountyId, expectedIndex);

        vm.prank(owner);
        judge.judgeAll(bountyId, llmInput);

        // The recorded candidate index must be strictly less than the eligible answer count.
        assertLt(expectedIndex, judge.eligibleAnswerCount(bountyId), "candidate index not < eligible count");

        // The bounty is marked judged but not yet finalized: it remains in Judging_Phase.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "bounty left Judging phase after judgeAll"
        );
    }

    /// @dev Produce a distinct, valid (1..4096 byte) answer for participant index `i`. Since n is
    ///      bounded to [1, 8], a single ASCII digit suffix yields distinct answers per index.
    function _answerFor(uint256 i) internal pure returns (string memory) {
        return string(abi.encodePacked("answer-", bytes1(uint8(48 + i))));
    }
}
