// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title NonMatchingRevealProp10Test
/// @notice Property-based test for non-matching reveal rejection.
// Feature: privacy-preserving-bounty-judge, Property 10: Non-matching reveal is rejected with no state change
contract NonMatchingRevealProp10Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 10: For any stored commitment and any `(answer, salt)` pair whose
    ///         `keccak256(abi.encodePacked(answer, salt, msg.sender, bountyId))` does not equal
    ///         that commitment, `revealAnswer` reverts with CommitmentMismatch, stores no answer,
    ///         and does not increase the eligible answer count.
    /// **Validates: Requirements 3.4, 4.4**
    function testFuzz_nonMatchingRevealRejected(
        uint256 submissionDeadline,
        uint256 revealDeadline,
        address caller,
        string calldata committedAnswer,
        bytes32 committedSalt,
        string calldata revealAnswerStr,
        bytes32 revealSalt
    ) public {
        // The reveal answer must have a UTF-8 byte length in [1, 4096] so the revert is driven by
        // the commitment mismatch and NOT by the InvalidAnswerLength guard (Req 3.8).
        uint256 revealLen = bytes(revealAnswerStr).length;
        vm.assume(revealLen >= 1 && revealLen <= 4096);

        // Place the chain clock and derive well-ordered, non-overflowing deadlines.
        uint256 creationTimestamp = block.timestamp;
        if (creationTimestamp == 0) {
            creationTimestamp = 1;
            vm.warp(creationTimestamp);
        }
        submissionDeadline = bound(submissionDeadline, creationTimestamp + 1, uint256(type(uint64).max) - 1);
        revealDeadline = bound(revealDeadline, submissionDeadline + 1, uint256(type(uint64).max));

        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://meta");

        // The genuine commitment binds (committedAnswer, committedSalt) to caller + bountyId.
        bytes32 commitment =
            keccak256(abi.encodePacked(committedAnswer, committedSalt, caller, bountyId));
        // A keccak256 hash is non-zero in practice; guard so submitCommitment's InvalidCommitment
        // check never triggers and the property stays scoped to a genuinely stored commitment.
        vm.assume(commitment != bytes32(0));

        // The reveal triple must hash to something DIFFERENT from the stored commitment so the
        // mismatch path (not a coincidental match) is exercised.
        bytes32 revealHash =
            keccak256(abi.encodePacked(revealAnswerStr, revealSalt, caller, bountyId));
        vm.assume(revealHash != commitment);

        // Store the commitment during Submission_Phase.
        vm.prank(caller);
        judge.submitCommitment(bountyId, commitment);

        // Advance into Reveal_Phase so the only remaining failure mode is the commitment mismatch.
        vm.warp(uint256(submissionDeadline) + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty not in Reveal phase"
        );

        // Non-matching reveal reverts with CommitmentMismatch.
        vm.prank(caller);
        vm.expectRevert(BountyJudge.CommitmentMismatch.selector);
        judge.revealAnswer(bountyId, revealAnswerStr, revealSalt);

        // No answer was stored: the eligible answer count is unchanged (still zero).
        assertEq(judge.eligibleAnswerCount(bountyId), 0, "eligible answer count increased");

        // The original commitment is preserved unchanged (Req 4.4).
        assertEq(judge.getCommitment(bountyId, caller), commitment, "stored commitment changed");
    }
}
