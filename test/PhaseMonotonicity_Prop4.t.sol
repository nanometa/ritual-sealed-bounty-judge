// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title PhaseMonotonicityProp4Test
/// @notice Property-based test for phase monotonicity of BountyJudge.
// Feature: privacy-preserving-bounty-judge, Property 4: Phase monotonicity
contract PhaseMonotonicityProp4Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 4: Phase monotonicity.
    /// For any bounty with no recorded winner and any two timestamps t1 <= t2,
    /// the ordinal of the phase at t1 is <= the ordinal of the phase at t2
    /// (phases only ever advance Submission -> Reveal -> Judging, never regress).
    ///
    /// **Validates: Requirements 1.2, 1.3, 1.4, 8.1**
    function testFuzz_PhaseMonotonicity(
        uint64 creationTime,
        uint64 submissionGap,
        uint64 revealGap,
        uint64 t1Raw,
        uint64 t2Raw
    ) public {
        // Bound the creation time well within uint64 to leave headroom for deadlines.
        // Keep timestamps non-zero and below a safe ceiling to avoid uint64 overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));

        // submissionDeadline must be strictly after creationTime; revealDeadline strictly after that.
        uint64 submissionDeadline = uint64(bound(submissionGap, 1, 1_000_000_000)) + creationTime;
        uint64 revealDeadline = submissionDeadline + uint64(bound(revealGap, 1, 1_000_000_000));

        // Create the bounty at creationTime.
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://meta");

        // Fuzz two read timestamps spanning the full lifecycle range, then order them t1 <= t2.
        // Allow timestamps past the reveal deadline so the Judging band is exercised.
        uint64 upper = revealDeadline + 1_000_000_000;
        uint64 t1 = uint64(bound(t1Raw, 1, upper));
        uint64 t2 = uint64(bound(t2Raw, 1, upper));
        if (t1 > t2) {
            (t1, t2) = (t2, t1);
        }

        // Read phase at t1.
        vm.warp(t1);
        BountyJudge.Phase phase1 = judge.getPhase(bountyId);

        // Read phase at t2 (>= t1).
        vm.warp(t2);
        BountyJudge.Phase phase2 = judge.getPhase(bountyId);

        // No winner has been recorded, so the phase ordinal must never regress.
        assertLe(uint8(phase1), uint8(phase2), "phase ordinal regressed for t1 <= t2");
    }
}
