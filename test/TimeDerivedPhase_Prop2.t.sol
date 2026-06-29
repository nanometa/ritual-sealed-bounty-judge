// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @notice Property-based test for the time-derived phase state machine.
// Feature: privacy-preserving-bounty-judge, Property 2: Phase is a pure function of time and state
contract TimeDerivedPhaseProp2Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// Property 2: Phase is a pure function of time and state.
    /// For any bounty with no recorded winner and any timestamp t:
    ///   - getPhase returns Submission when t <= submissionDeadline,
    ///   - Reveal when submissionDeadline < t <= revealDeadline,
    ///   - Judging when t > revealDeadline.
    ///
    /// **Validates: Requirements 1.2, 1.3, 1.4, 8.1**
    function testFuzz_phaseIsPureFunctionOfTime(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        uint64 t
    ) public {
        // Bound all values well below uint64 max to avoid overflow when summing offsets.
        // Deadlines and timestamps stay within a ~1e9-second contest-scale window.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Create the bounty at creationTime, where submissionDeadline > creationTime holds.
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // Sample t across all three phase bands (including 0 .. well past the reveal deadline).
        t = uint64(bound(t, 0, revealDeadline + 1_000_000_000));

        // Warp to the target timestamp and read the derived phase.
        vm.warp(t);
        BountyJudge.Phase phase = judge.getPhase(bountyId);

        if (t <= submissionDeadline) {
            assertEq(
                uint256(phase),
                uint256(BountyJudge.Phase.Submission),
                "t <= submissionDeadline must be Submission"
            );
        } else if (t <= revealDeadline) {
            assertEq(
                uint256(phase),
                uint256(BountyJudge.Phase.Reveal),
                "submissionDeadline < t <= revealDeadline must be Reveal"
            );
        } else {
            assertEq(
                uint256(phase),
                uint256(BountyJudge.Phase.Judging),
                "t > revealDeadline must be Judging"
            );
        }
    }
}
