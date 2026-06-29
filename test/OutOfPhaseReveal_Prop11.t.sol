// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title OutOfPhaseRevealProp11Test
/// @notice Property-based test for rejecting reveals outside Reveal_Phase.
// Feature: privacy-preserving-bounty-judge, Property 11: Reveal is impossible outside Reveal_Phase
contract OutOfPhaseRevealProp11Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 11: Reveal is impossible outside Reveal_Phase.
    /// For any bounty whose current phase is NOT Reveal (either Submission, i.e.
    /// block.timestamp <= submissionDeadline, or Judging, i.e. block.timestamp >
    /// revealDeadline), revealAnswer reverts with NotRevealPhase and leaves all state
    /// unchanged. A genuine, verifiable commitment is submitted during Submission_Phase
    /// first, so a revert is attributable to the phase guard rather than NoCommitment.
    ///
    /// **Validates: Requirements 3.5, 8.4**
    function testFuzz_revealImpossibleOutsideRevealPhase(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        uint64 tRaw,
        bool inJudgingBand,
        string calldata answer,
        bytes32 salt,
        address caller
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 2, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Constrain the fuzzed answer to a valid length in [1, 4096] bytes so a revert is
        // attributable to the phase guard rather than InvalidAnswerLength.
        bytes memory answerBytes = bytes(answer);
        if (answerBytes.length == 0) {
            answerBytes = bytes("a");
        } else if (answerBytes.length > 4096) {
            bytes memory trimmed = new bytes(4096);
            for (uint256 i = 0; i < 4096; i++) {
                trimmed[i] = answerBytes[i];
            }
            answerBytes = trimmed;
        }
        string memory boundedAnswer = string(answerBytes);

        // Create the bounty during Submission_Phase.
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // Submit a genuine commitment during Submission_Phase so the caller has a commitment.
        bytes32 commitment =
            keccak256(abi.encodePacked(boundedAnswer, salt, caller, bountyId));
        vm.prank(caller);
        judge.submitCommitment(bountyId, commitment);

        // Pick a non-Reveal timestamp: either the Submission band
        // [creationTime, submissionDeadline] or the Judging band (revealDeadline, +).
        uint256 t;
        if (inJudgingBand) {
            t = bound(uint256(tRaw), revealDeadline + 1, uint256(revealDeadline) + 1_000_000_000);
        } else {
            t = bound(uint256(tRaw), creationTime, submissionDeadline);
        }
        vm.warp(t);

        // Sanity: confirm we are genuinely outside Reveal_Phase.
        assertTrue(
            judge.getPhase(bountyId) != BountyJudge.Phase.Reveal,
            "expected phase to be outside Reveal"
        );

        // Revealing outside Reveal_Phase must revert with NotRevealPhase.
        vm.prank(caller);
        vm.expectRevert(BountyJudge.NotRevealPhase.selector);
        judge.revealAnswer(bountyId, boundedAnswer, salt);

        // No eligible answer may have been recorded (state unchanged).
        assertEq(
            judge.eligibleAnswerCount(bountyId),
            0,
            "no eligible answer must be recorded after an out-of-phase reveal"
        );
    }
}
