// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title AntiCopyingProp13Test
/// @notice Property-based test that commitments are bound to the submitting address and the
///         bountyId, defeating copy-paste of another participant's commitment value.
// Feature: privacy-preserving-bounty-judge, Property 13: Commitments are bound to address and bounty (anti-copying)
contract AntiCopyingProp13Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 13: For any victim commitment
    ///         `keccak256(abi.encodePacked(answer, salt, victim, bountyId))`, if a different
    ///         attacker address copies that exact 32-byte commitment value and submits it under
    ///         their own address, the attacker is unable to reveal `(answer, salt)` — the
    ///         recomputed hash uses the attacker's address and therefore cannot equal the stored
    ///         commitment, so the reveal reverts `CommitmentMismatch` and no eligible answer is
    ///         recorded.
    ///
    /// **Validates: Requirements 4.2**
    function testFuzz_commitmentsBoundToAddress(
        bytes calldata answerBytes,
        bytes32 salt,
        address victim,
        address attacker,
        uint256 submissionDeadline,
        uint256 revealDeadline
    ) public {
        // The anti-copying guarantee is about two distinct addresses.
        vm.assume(victim != attacker);

        // Bound the answer to the valid UTF-8 byte-length window [1, 4096] (Req 3.8) so the
        // reveal reaches the hash comparison rather than failing the length guard. The slice
        // length must not exceed the fuzzed bytes' length, so cap it accordingly.
        vm.assume(answerBytes.length > 0);
        uint256 maxLen = answerBytes.length < 4096 ? answerBytes.length : 4096;
        uint256 len = bound(answerBytes.length, 1, maxLen);
        string memory answer = string(answerBytes[:len]);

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

        // Compute the victim's commitment AFTER creation so bountyId is correct. The attacker
        // copies this exact 32-byte value and submits it under their own address.
        bytes32 victimCommitment = keccak256(abi.encodePacked(answer, salt, victim, bountyId));

        vm.prank(attacker);
        judge.submitCommitment(bountyId, victimCommitment);

        // Move into Reveal_Phase.
        vm.warp(uint256(submissionDeadline) + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty not in Reveal phase"
        );

        // The attacker reveals the copied (answer, salt). The contract recomputes the hash with
        // the attacker's address, so it cannot match the stored (victim-bound) commitment.
        vm.prank(attacker);
        vm.expectRevert(BountyJudge.CommitmentMismatch.selector);
        judge.revealAnswer(bountyId, answer, salt);

        // No eligible answer was recorded: the copied commitment is unrevealable.
        assertEq(judge.eligibleAnswerCount(bountyId), 0, "attacker should not become eligible");
    }
}
