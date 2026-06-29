// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title OwnerOnlyProp15Test
/// @notice Property-based test that owner-only actions reject every non-owner caller.
// Feature: privacy-preserving-bounty-judge, Property 15: Owner-only actions reject every non-owner caller
contract OwnerOnlyProp15Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 15: For any caller address that is not the recorded owner of a bounty,
    ///         both `judgeAll` and `finalizeWinner` revert with NotOwner and leave all bounty
    ///         state unchanged.
    ///
    /// The test fuzzes a non-owner caller (constrained to differ from both the owner and the
    /// participant). The owner (address(0xB0B)) creates a bounty; a distinct participant commits
    /// and reveals a genuine answer; time is warped into Judging_Phase. A non-owner call to
    /// `judgeAll` must revert NotOwner and leave the bounty unjudged. The owner then judges the
    /// bounty (to set up finalization). A non-owner call to `finalizeWinner` must likewise revert
    /// NotOwner, and `getWinner` must report `recorded == false` afterwards, proving no winner
    /// state was mutated by the unauthorized call.
    ///
    /// **Validates: Requirements 5.6, 6.6, 7.2, 7.3**
    function testFuzz_ownerOnlyActionsRejectNonOwner(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        bytes calldata rawAnswer,
        bytes32 salt,
        address nonOwner,
        bytes calldata llmInput
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Distinct, fixed roles. The participant is also not the owner (Req note).
        address owner = address(0xB0B);
        address participant = address(0xA11CE);

        // The fuzzed non-owner must differ from the owner so the NotOwner guard is exercised.
        // It must also differ from the participant so the participant's prank state is untouched.
        vm.assume(nonOwner != owner);
        vm.assume(nonOwner != participant);

        // Build a valid answer whose UTF-8 byte length is constrained to [1, 4096].
        string memory answer = _buildAnswer(rawAnswer);

        // ----- Submission_Phase: owner creates the bounty -----
        vm.warp(creationTime);
        vm.prank(owner);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // The participant commits genuinely.
        bytes32 commitment = keccak256(abi.encodePacked(answer, salt, participant, bountyId));
        vm.prank(participant);
        judge.submitCommitment(bountyId, commitment);

        // ----- Reveal_Phase: participant reveals so there is >= 1 eligible answer -----
        vm.warp(submissionDeadline + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty not in Reveal phase"
        );
        vm.prank(participant);
        judge.revealAnswer(bountyId, answer, salt);
        assertEq(judge.eligibleAnswerCount(bountyId), 1, "expected exactly one eligible answer");

        // ----- Judging_Phase -----
        vm.warp(revealDeadline + 1);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "bounty not in Judging phase"
        );

        // A non-owner call to judgeAll reverts NotOwner and leaves the bounty unjudged.
        vm.prank(nonOwner);
        vm.expectRevert(BountyJudge.NotOwner.selector);
        judge.judgeAll(bountyId, llmInput);

        // Confirm the failed call changed nothing: still in Judging_Phase (not finalized) and no
        // winner recorded.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "phase changed after non-owner judgeAll"
        );
        (bool recordedAfterJudge, , ) = judge.getWinner(bountyId);
        assertFalse(recordedAfterJudge, "winner recorded after non-owner judgeAll");

        // ----- Owner judges (sets up finalize) -----
        vm.prank(owner);
        judge.judgeAll(bountyId, llmInput);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "owner judgeAll should leave bounty in Judging phase"
        );

        // A non-owner call to finalizeWinner reverts NotOwner and records no winner.
        vm.prank(nonOwner);
        vm.expectRevert(BountyJudge.NotOwner.selector);
        judge.finalizeWinner(bountyId, 0);

        // getWinner must still report recorded == false after the unauthorized finalize attempt.
        (bool recorded, uint256 winnerIndex, address winner) = judge.getWinner(bountyId);
        assertFalse(recorded, "winner recorded after non-owner finalizeWinner");
        assertEq(winnerIndex, 0, "winnerIndex mutated after non-owner finalizeWinner");
        assertEq(winner, address(0), "winner mutated after non-owner finalizeWinner");

        // The bounty remains in Judging_Phase: the unauthorized finalize did not advance it.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "phase changed after non-owner finalizeWinner"
        );
    }

    /// @notice Construct a valid answer of byte length in [1, 4096] from fuzzed bytes, always
    ///         including a guaranteed non-empty prefix so the length lower bound holds.
    function _buildAnswer(bytes calldata rawAnswer) internal pure returns (string memory) {
        // A small fixed multibyte UTF-8 prefix: U+2713 (✓, 3 bytes) => non-empty by construction.
        bytes memory prefix = hex"e29c93";

        uint256 maxFuzz = 4096 - prefix.length;
        uint256 take = rawAnswer.length;
        if (take > maxFuzz) {
            take = maxFuzz;
        }

        bytes memory combined = new bytes(prefix.length + take);
        for (uint256 i = 0; i < prefix.length; i++) {
            combined[i] = prefix[i];
        }
        for (uint256 j = 0; j < take; j++) {
            combined[prefix.length + j] = rawAnswer[j];
        }
        return string(combined);
    }
}
