// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title OutOfPhaseSubmissionProp8Test
/// @notice Property-based test for rejecting commitments outside Submission_Phase.
// Feature: privacy-preserving-bounty-judge, Property 8: Submission is impossible outside Submission_Phase
contract OutOfPhaseSubmissionProp8Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 8: Submission is impossible outside Submission_Phase.
    /// For any bounty whose current phase is not Submission (any timestamp after the
    /// submission deadline, covering both the Reveal and Judging bands), submitCommitment
    /// reverts with NotSubmissionPhase and stores no commitment for the caller.
    ///
    /// **Validates: Requirements 2.3, 4.5, 8.3**
    function testFuzz_submissionImpossibleOutsideSubmissionPhase(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        uint64 tRaw,
        bytes32 commitment,
        address caller
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Create the bounty during Submission_Phase (submissionDeadline > creationTime holds).
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // A non-zero commitment so a revert is attributable to the phase guard, not InvalidCommitment.
        if (commitment == bytes32(0)) {
            commitment = bytes32(uint256(1));
        }

        // Fuzz a timestamp strictly after the submission deadline, spanning the Reveal band
        // (submissionDeadline < t <= revealDeadline) and the Judging band (t > revealDeadline).
        uint256 t = bound(
            uint256(tRaw),
            submissionDeadline + 1,
            uint256(revealDeadline) + 1_000_000_000
        );
        vm.warp(t);

        // Sanity: confirm we are genuinely outside Submission_Phase.
        assertTrue(
            judge.getPhase(bountyId) != BountyJudge.Phase.Submission,
            "expected phase to be outside Submission"
        );

        // Submitting a commitment outside Submission_Phase must revert with NotSubmissionPhase.
        vm.prank(caller);
        vm.expectRevert(BountyJudge.NotSubmissionPhase.selector);
        judge.submitCommitment(bountyId, commitment);

        // No commitment may have been stored for the caller.
        assertEq(
            judge.getCommitment(bountyId, caller),
            bytes32(0),
            "no commitment must be stored after an out-of-phase submission"
        );
    }
}
