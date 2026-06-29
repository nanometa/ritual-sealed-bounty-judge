// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title SingleEligibilityProp12Test
/// @notice Property-based test that a participant becomes eligible at most once.
// Feature: privacy-preserving-bounty-judge, Property 12: A participant becomes eligible at most once
contract SingleEligibilityProp12Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 12: For any participant who has already revealed successfully, a
    ///         subsequent `revealAnswer` reverts with AlreadyRevealed and leaves the existing
    ///         eligible answer and eligible answer count unchanged.
    ///
    /// The test commits + reveals a genuine answer exactly once (count == 1), then calls
    /// revealAnswer a second time during Reveal_Phase (with either the same or different
    /// arguments) and asserts the revert plus the unchanged count and stored entry.
    ///
    /// **Validates: Requirements 3.7**
    function testFuzz_participantEligibleAtMostOnce(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        address caller,
        bytes calldata answerBytes,
        bytes32 salt,
        // Inputs for the second (rejected) reveal attempt.
        bytes calldata answer2Bytes,
        bytes32 salt2
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 2, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Constrain the genuine answer to a valid UTF-8 byte length in [1, 4096] (Req 3.8).
        string memory answer = _boundedAnswer(answerBytes);

        // ----- Submission_Phase: commit the genuine answer -----
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://meta");

        bytes32 commitment = keccak256(abi.encodePacked(answer, salt, caller, bountyId));
        vm.prank(caller);
        judge.submitCommitment(bountyId, commitment);

        // ----- Reveal_Phase: reveal genuinely exactly once -----
        // Land strictly after the submission deadline and at/before the reveal deadline so
        // there is still room for a second reveal attempt in the same phase.
        uint256 revealTime = submissionDeadline + 1;
        vm.warp(revealTime);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty not in Reveal phase"
        );

        vm.prank(caller);
        judge.revealAnswer(bountyId, answer, salt);

        // The participant is now eligible exactly once.
        assertEq(judge.eligibleAnswerCount(bountyId), 1, "expected exactly one eligible answer");
        (address p0, string memory a0) = judge.eligibleAnswerAt(bountyId, 0);
        assertEq(p0, caller, "eligible entry participant mismatch");
        assertEq(a0, answer, "eligible entry answer mismatch");

        // ----- Second reveal attempt: must revert AlreadyRevealed and change nothing -----
        // Use a second answer that is still a valid length so the revert is attributable to
        // AlreadyRevealed rather than InvalidAnswerLength. The arguments may be the same as the
        // first reveal or different; either way the prior reveal makes the call illegal.
        string memory answer2 = _boundedAnswer(answer2Bytes);

        // Still in Reveal_Phase before the second attempt.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty left Reveal phase before second reveal"
        );

        vm.prank(caller);
        vm.expectRevert(BountyJudge.AlreadyRevealed.selector);
        judge.revealAnswer(bountyId, answer2, salt2);

        // The existing eligible answer and count are unchanged.
        assertEq(judge.eligibleAnswerCount(bountyId), 1, "eligible count changed after rejected reveal");
        (address p0After, string memory a0After) = judge.eligibleAnswerAt(bountyId, 0);
        assertEq(p0After, caller, "eligible entry participant changed");
        assertEq(a0After, answer, "eligible entry answer changed");
    }

    /// @dev Produce an answer string whose UTF-8 byte length is in [1, 4096]. When the fuzzed
    ///      input is empty, fall back to a single byte so the genuine reveal always has a valid
    ///      length (Req 3.8) and the property exercises only the AlreadyRevealed path.
    function _boundedAnswer(bytes calldata raw) internal pure returns (string memory) {
        if (raw.length == 0) {
            return "a";
        }
        uint256 len = raw.length;
        if (len > 4096) {
            len = 4096;
        }
        return string(raw[:len]);
    }
}
