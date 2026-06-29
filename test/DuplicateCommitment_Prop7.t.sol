// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title DuplicateCommitmentProp7Test
/// @notice Property-based test for duplicate commitment rejection.
// Feature: privacy-preserving-bounty-judge, Property 7: Duplicate commitment is rejected and original preserved
contract DuplicateCommitmentProp7Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 7: For any bounty and caller that already has a stored commitment, a
    ///         second `submitCommitment` call reverts with `CommitmentAlreadyExists` and leaves the
    ///         originally stored commitment unchanged.
    /// **Validates: Requirements 2.5, 4.6**
    function testFuzz_duplicateCommitmentRejectedOriginalPreserved(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        address caller,
        bytes32 firstCommitment,
        bytes32 secondCommitment
    ) public {
        // Bound time values well below uint64 max so summing offsets cannot overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Both commitments must be non-zero (zero is rejected as InvalidCommitment, a different
        // path). Map any fuzzed zero value to a sentinel non-zero value.
        if (firstCommitment == bytes32(0)) firstCommitment = bytes32(uint256(1));
        if (secondCommitment == bytes32(0)) secondCommitment = bytes32(uint256(2));

        // Create the bounty during Submission_Phase (now == creationTime <= submissionDeadline).
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // First commitment from the caller succeeds and is stored.
        vm.prank(caller);
        judge.submitCommitment(bountyId, firstCommitment);
        assertEq(
            judge.getCommitment(bountyId, caller),
            firstCommitment,
            "first commitment not stored as supplied"
        );

        // A second commitment from the same caller must revert, regardless of its value.
        vm.prank(caller);
        vm.expectRevert(BountyJudge.CommitmentAlreadyExists.selector);
        judge.submitCommitment(bountyId, secondCommitment);

        // The originally stored commitment is preserved unchanged.
        assertEq(
            judge.getCommitment(bountyId, caller),
            firstCommitment,
            "original commitment was modified by rejected duplicate"
        );
    }
}
