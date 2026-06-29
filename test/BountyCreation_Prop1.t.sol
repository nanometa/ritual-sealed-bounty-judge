// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title BountyCreationProp1Test
/// @notice Property-based test for valid bounty creation.
// Feature: privacy-preserving-bounty-judge, Property 1: Creation initializes a valid, well-ordered bounty in Submission phase
contract BountyCreationProp1Test is Test {
    BountyJudge internal judge;

    // Mirror of the contract event so we can assert it via vm.expectEmit. The
    // deadlines (stored internally) are surfaced exactly through this event,
    // letting us assert they were stored as supplied without an extra getter.
    event BountyCreated(
        uint256 indexed bountyId,
        address indexed owner,
        uint64 submissionDeadline,
        uint64 revealDeadline
    );

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 1: For any creation timestamp and any deadline pair where
    ///         `submissionDeadline > creationTimestamp` and `revealDeadline > submissionDeadline`,
    ///         after `createBounty` the bounty is in Submission_Phase, stores both deadlines
    ///         exactly, records `msg.sender` as owner, and satisfies
    ///         `creationTimestamp < submissionDeadline < revealDeadline`.
    /// **Validates: Requirements 1.1, 1.6, 7.1**
    function testFuzz_creationInitializesValidWellOrderedBounty(
        uint256 creationTimestamp,
        uint256 submissionDeadline,
        uint256 revealDeadline,
        address owner
    ) public {
        // Place the chain clock at the fuzzed creation timestamp. Bound it well below
        // uint64 max so there is room for two strictly-greater, non-overflowing deadlines.
        creationTimestamp = bound(creationTimestamp, 1, uint256(type(uint64).max) - 2);
        vm.warp(creationTimestamp);

        // Well-ordered, non-overflowing deadlines: creation < submission < reveal <= uint64 max.
        submissionDeadline = bound(submissionDeadline, creationTimestamp + 1, uint256(type(uint64).max) - 1);
        revealDeadline = bound(revealDeadline, submissionDeadline + 1, uint256(type(uint64).max));

        // The generated ordering must hold (sanity for the assertion clause).
        assertLt(creationTimestamp, submissionDeadline, "creation !< submission");
        assertLt(submissionDeadline, revealDeadline, "submission !< reveal");

        uint256 expectedId = judge.nextBountyId();

        // Expect BountyCreated with the exact owner and deadlines we supply. This is the
        // observable proof that both deadlines were stored exactly and the owner recorded.
        vm.expectEmit(true, true, true, true);
        emit BountyCreated(expectedId, owner, uint64(submissionDeadline), uint64(revealDeadline));

        vm.prank(owner);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://meta");

        // Sequential id assigned and counter incremented.
        assertEq(bountyId, expectedId, "unexpected bountyId");
        assertEq(judge.nextBountyId(), expectedId + 1, "nextBountyId not incremented");

        // The freshly created bounty is in Submission_Phase.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Submission),
            "new bounty not in Submission phase"
        );
    }
}
