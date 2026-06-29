// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title CommitmentStorageProp6Test
/// @notice Property-based test for commitment storage without plaintext exposure.
// Feature: privacy-preserving-bounty-judge, Property 6: Commitment stored without plaintext
contract CommitmentStorageProp6Test is Test {
    BountyJudge internal judge;

    // Mirror of the contract event so we can assert it via vm.expectEmit.
    event CommitmentSubmitted(uint256 indexed bountyId, address indexed participant);

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 6: For any existing bounty in Submission_Phase, any caller with no prior
    ///         commitment, and any non-zero `commitment`, `submitCommitment` stores exactly that
    ///         32-byte value for that caller and bountyId, exposes no plaintext, and
    ///         `getCommitment` returns exactly the stored value.
    /// **Validates: Requirements 2.1, 2.7, 4.1**
    function testFuzz_commitmentStoredWithoutPlaintext(
        uint256 submissionDeadline,
        uint256 revealDeadline,
        address caller,
        bytes32 commitment
    ) public {
        // Non-zero commitment is required by the contract (Req 2.4); Property 6 scopes to
        // the valid, non-zero case.
        vm.assume(commitment != bytes32(0));

        // Place the chain clock and derive well-ordered, non-overflowing deadlines so the
        // freshly created bounty sits in Submission_Phase.
        uint256 creationTimestamp = block.timestamp;
        if (creationTimestamp == 0) {
            creationTimestamp = 1;
            vm.warp(creationTimestamp);
        }
        submissionDeadline = bound(submissionDeadline, creationTimestamp + 1, uint256(type(uint64).max) - 1);
        revealDeadline = bound(revealDeadline, submissionDeadline + 1, uint256(type(uint64).max));

        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://meta");

        // Precondition: the bounty is in Submission_Phase and the caller has no prior commitment.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Submission),
            "bounty not in Submission phase"
        );
        assertEq(judge.getCommitment(bountyId, caller), bytes32(0), "caller already has a commitment");

        // The submission emits exactly CommitmentSubmitted(bountyId, caller) and stores no plaintext.
        vm.expectEmit(true, true, false, false);
        emit CommitmentSubmitted(bountyId, caller);

        vm.prank(caller);
        judge.submitCommitment(bountyId, commitment);

        // getCommitment returns exactly the 32-byte value that was submitted.
        assertEq(judge.getCommitment(bountyId, caller), commitment, "stored commitment mismatch");

        // The bounty remains in Submission_Phase; storing a commitment does not advance the
        // lifecycle nor create any eligible answer / plaintext exposure.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Submission),
            "phase changed after submitCommitment"
        );
    }
}
