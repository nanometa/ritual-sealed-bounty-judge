// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title DeadlineOrderingProp5Test
/// @notice Property-based test asserting that invalid deadline ordering on `createBounty`
///         reverts with the specific error identifying the violated constraint and leaves
///         contract state (notably `nextBountyId`) unchanged.
// Feature: privacy-preserving-bounty-judge, Property 5: Invalid deadline ordering reverts and stores nothing
contract DeadlineOrderingProp5Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 5: For any deadline pair violating
    ///         `submissionDeadline > creationTimestamp` OR `revealDeadline > submissionDeadline`,
    ///         `createBounty` reverts with the error identifying the violated constraint
    ///         (SubmissionNotAfterCreation when submissionDeadline <= now;
    ///         RevealNotAfterSubmission when revealDeadline <= submissionDeadline) and leaves
    ///         `nextBountyId` and all bounty state unchanged.
    /// **Validates: Requirements 1.7**
    function testFuzz_invalidDeadlineOrderingRevertsAndStoresNothing(
        uint256 creationTimestamp,
        uint256 submissionDeadline,
        uint256 revealDeadline,
        bool violateSubmission
    ) public {
        // Place the chain clock at a non-trivial, non-overflowing timestamp so we can build
        // submission deadlines at or before "now" (the submission violation) without underflow.
        creationTimestamp = bound(creationTimestamp, 1, uint256(type(uint64).max) - 1);
        vm.warp(creationTimestamp);

        uint256 nowTs = block.timestamp;
        uint256 idBefore = judge.nextBountyId();

        if (violateSubmission) {
            // Case A: submissionDeadline <= creationTimestamp -> SubmissionNotAfterCreation.
            // The contract checks the submission constraint first, so revealDeadline is irrelevant.
            submissionDeadline = bound(submissionDeadline, 0, nowTs);
            vm.expectRevert(BountyJudge.SubmissionNotAfterCreation.selector);
            judge.createBounty(submissionDeadline, revealDeadline, "ipfs://meta");
        } else {
            // Case B: submissionDeadline is valid (> now) but revealDeadline <= submissionDeadline
            // -> RevealNotAfterSubmission.
            submissionDeadline = bound(submissionDeadline, nowTs + 1, type(uint64).max);
            revealDeadline = bound(revealDeadline, 0, submissionDeadline);
            vm.expectRevert(BountyJudge.RevealNotAfterSubmission.selector);
            judge.createBounty(submissionDeadline, revealDeadline, "ipfs://meta");
        }

        // The revert must leave the bounty counter unchanged (nothing stored).
        assertEq(judge.nextBountyId(), idBefore, "nextBountyId changed after a reverted createBounty");
    }
}
