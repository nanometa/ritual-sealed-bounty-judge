// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title RevealCasesUnitTest
/// @notice Explicit (non-fuzz) unit/edge tests covering the required 12-case reveal matrix from
///         the design's Testing Strategy. Each case is its own `test_` function asserting the
///         exact success or revert behaviour, including emitted events for the success path.
///
/// **Validates: Requirements 9.3, 2.4, 2.5, 3.4, 3.5, 3.6, 3.7, 3.8, 5.5, 6.3, 6.4, 6.5**
contract RevealCasesUnitTest is Test {
    BountyJudge internal judge;

    // Mirrors of the contract events for vm.expectEmit assertions.
    event AnswerRevealed(uint256 indexed bountyId, address indexed participant, uint256 index);

    // Fixed actors.
    address internal owner = address(0xA11CE);
    address internal alice = address(0xBEEF);
    address internal bob = address(0xCAFE);
    address internal stranger = address(0xDEAD);

    // Fixed timeline. creation < submissionDeadline < revealDeadline.
    uint256 internal constant CREATION = 1_000;
    uint256 internal constant SUBMISSION_DEADLINE = 2_000;
    uint256 internal constant REVEAL_DEADLINE = 3_000;

    // Reusable answer/salt for the genuine-commitment cases.
    string internal constant ANSWER = "the correct answer";
    bytes32 internal constant SALT = keccak256("salt-v1");

    function setUp() public {
        judge = new BountyJudge();
        vm.warp(CREATION);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    /// @notice Create a bounty owned by `owner` on the fixed timeline.
    function _createBounty() internal returns (uint256 bountyId) {
        vm.prank(owner);
        bountyId = judge.createBounty(SUBMISSION_DEADLINE, REVEAL_DEADLINE, "ipfs://metadata");
    }

    /// @notice Compute the commitment exactly as the contract recomputes it on reveal.
    function _commitment(string memory answer, bytes32 salt, address sender, uint256 bountyId)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encodePacked(answer, salt, sender, bountyId));
    }

    /// @notice Warp into the Submission phase (at/before submission deadline).
    function _warpSubmission() internal {
        vm.warp(SUBMISSION_DEADLINE);
    }

    /// @notice Warp into the Reveal phase (strictly after submission deadline, at/before reveal).
    function _warpReveal() internal {
        vm.warp(SUBMISSION_DEADLINE + 1);
    }

    /// @notice Warp into the Judging phase (strictly after reveal deadline).
    function _warpJudging() internal {
        vm.warp(REVEAL_DEADLINE + 1);
    }

    /// @notice Commit `alice`'s genuine answer during Submission phase, returning the bountyId.
    function _bountyWithAliceCommitment() internal returns (uint256 bountyId) {
        bountyId = _createBounty();
        bytes32 c = _commitment(ANSWER, SALT, alice, bountyId);
        vm.prank(alice);
        judge.submitCommitment(bountyId, c);
    }

    /// @notice Build a bounty with one revealed eligible answer (alice), judged, in Judging phase.
    function _bountyJudgedWithOneEntry() internal returns (uint256 bountyId) {
        bountyId = _bountyWithAliceCommitment();
        _warpReveal();
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);
        _warpJudging();
        vm.prank(owner);
        judge.judgeAll(bountyId, hex"01");
    }

    // ------------------------------------------------------------------
    // Case 1: Matching reveal succeeds
    // ------------------------------------------------------------------

    /// Case 1: Commit H(answer,salt,sender,id); warp to Reveal; reveal same triple ->
    /// succeeds, eligible answer recorded at index 0, AnswerRevealed emitted.
    function test_matchingReveal_succeedsAndRecordsEligibleAnswer() public {
        uint256 bountyId = _bountyWithAliceCommitment();
        _warpReveal();

        vm.expectEmit(true, true, false, true);
        emit AnswerRevealed(bountyId, alice, 0);

        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);

        assertEq(judge.eligibleAnswerCount(bountyId), 1, "expected one eligible answer");
        (address participant, string memory storedAnswer) = judge.eligibleAnswerAt(bountyId, 0);
        assertEq(participant, alice, "participant mismatch");
        assertEq(keccak256(bytes(storedAnswer)), keccak256(bytes(ANSWER)), "answer mismatch");
    }

    // ------------------------------------------------------------------
    // Case 2: Non-matching reveal -> CommitmentMismatch
    // ------------------------------------------------------------------

    /// Case 2a: altered answer -> CommitmentMismatch; eligible count unchanged.
    function test_nonMatchingReveal_alteredAnswer_revertsCommitmentMismatch() public {
        uint256 bountyId = _bountyWithAliceCommitment();
        _warpReveal();

        vm.expectRevert(BountyJudge.CommitmentMismatch.selector);
        vm.prank(alice);
        judge.revealAnswer(bountyId, "a different answer", SALT);

        assertEq(judge.eligibleAnswerCount(bountyId), 0, "count must stay zero on mismatch");
    }

    /// Case 2b: altered salt -> CommitmentMismatch; eligible count unchanged.
    function test_nonMatchingReveal_alteredSalt_revertsCommitmentMismatch() public {
        uint256 bountyId = _bountyWithAliceCommitment();
        _warpReveal();

        vm.expectRevert(BountyJudge.CommitmentMismatch.selector);
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, keccak256("a-different-salt"));

        assertEq(judge.eligibleAnswerCount(bountyId), 0, "count must stay zero on mismatch");
    }

    // ------------------------------------------------------------------
    // Case 3: Wrong-phase reveal too early (during Submission) -> NotRevealPhase
    // ------------------------------------------------------------------

    function test_revealTooEarly_duringSubmission_revertsNotRevealPhase() public {
        uint256 bountyId = _bountyWithAliceCommitment();
        _warpSubmission();
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Submission),
            "expected Submission phase"
        );

        vm.expectRevert(BountyJudge.NotRevealPhase.selector);
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);

        assertEq(judge.eligibleAnswerCount(bountyId), 0, "no eligible answer expected");
    }

    // ------------------------------------------------------------------
    // Case 4: Wrong-phase reveal too late (during Judging) -> NotRevealPhase
    // ------------------------------------------------------------------

    function test_revealTooLate_duringJudging_revertsNotRevealPhase() public {
        uint256 bountyId = _bountyWithAliceCommitment();
        _warpJudging();
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Judging),
            "expected Judging phase"
        );

        vm.expectRevert(BountyJudge.NotRevealPhase.selector);
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);

        assertEq(judge.eligibleAnswerCount(bountyId), 0, "no eligible answer expected");
    }

    // ------------------------------------------------------------------
    // Case 5: Reveal with no commitment -> NoCommitment
    // ------------------------------------------------------------------

    function test_revealWithoutCommitment_revertsNoCommitment() public {
        uint256 bountyId = _createBounty();
        _warpReveal();

        // `stranger` never submitted a commitment.
        vm.expectRevert(BountyJudge.NoCommitment.selector);
        vm.prank(stranger);
        judge.revealAnswer(bountyId, ANSWER, SALT);
    }

    // ------------------------------------------------------------------
    // Case 6: Duplicate commitment -> CommitmentAlreadyExists; original preserved
    // ------------------------------------------------------------------

    function test_duplicateCommitment_revertsAndPreservesOriginal() public {
        uint256 bountyId = _createBounty();
        bytes32 c1 = keccak256("commitment-one");
        bytes32 c2 = keccak256("commitment-two");

        vm.prank(alice);
        judge.submitCommitment(bountyId, c1);

        vm.expectRevert(BountyJudge.CommitmentAlreadyExists.selector);
        vm.prank(alice);
        judge.submitCommitment(bountyId, c2);

        assertEq(judge.getCommitment(bountyId, alice), c1, "original commitment must be preserved");
    }

    // ------------------------------------------------------------------
    // Case 7: Owner-only enforcement -> NotOwner
    // ------------------------------------------------------------------

    function test_judgeAll_byNonOwner_revertsNotOwner() public {
        uint256 bountyId = _bountyWithAliceCommitment();
        _warpReveal();
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);
        _warpJudging();

        vm.expectRevert(BountyJudge.NotOwner.selector);
        vm.prank(stranger);
        judge.judgeAll(bountyId, hex"01");
    }

    function test_finalizeWinner_byNonOwner_revertsNotOwner() public {
        uint256 bountyId = _bountyJudgedWithOneEntry();

        vm.expectRevert(BountyJudge.NotOwner.selector);
        vm.prank(stranger);
        judge.finalizeWinner(bountyId, 0);

        (bool recorded,,) = judge.getWinner(bountyId);
        assertFalse(recorded, "no winner should be recorded");
    }

    // ------------------------------------------------------------------
    // Case 8: winnerIndex out of range -> WinnerIndexOutOfRange; no winner
    // ------------------------------------------------------------------

    function test_finalizeWinner_indexOutOfRange_revertsAndRecordsNoWinner() public {
        uint256 bountyId = _bountyJudgedWithOneEntry();
        uint256 n = judge.eligibleAnswerCount(bountyId); // n == 1

        vm.expectRevert(BountyJudge.WinnerIndexOutOfRange.selector);
        vm.prank(owner);
        judge.finalizeWinner(bountyId, n); // index n is out of [0, n-1]

        (bool recorded,,) = judge.getWinner(bountyId);
        assertFalse(recorded, "no winner should be recorded");
    }

    // ------------------------------------------------------------------
    // Case 9: Double finalization -> AlreadyFinalized; winner preserved
    // ------------------------------------------------------------------

    function test_doubleFinalization_revertsAndPreservesWinner() public {
        uint256 bountyId = _bountyJudgedWithOneEntry();

        vm.prank(owner);
        judge.finalizeWinner(bountyId, 0);

        (bool recorded1, uint256 idx1, address winner1) = judge.getWinner(bountyId);
        assertTrue(recorded1, "winner should be recorded after first finalize");
        assertEq(idx1, 0, "winner index mismatch");
        assertEq(winner1, alice, "winner address mismatch");

        // Second finalization (any index) reverts AlreadyFinalized.
        vm.expectRevert(BountyJudge.AlreadyFinalized.selector);
        vm.prank(owner);
        judge.finalizeWinner(bountyId, 0);

        (bool recorded2, uint256 idx2, address winner2) = judge.getWinner(bountyId);
        assertTrue(recorded2, "winner must remain recorded");
        assertEq(idx2, idx1, "winner index must be preserved");
        assertEq(winner2, winner1, "winner address must be preserved");
    }

    // ------------------------------------------------------------------
    // Case 10: Zero/empty/4097-byte boundaries
    // ------------------------------------------------------------------

    /// Case 10a: zero commitment -> InvalidCommitment.
    function test_zeroCommitment_revertsInvalidCommitment() public {
        uint256 bountyId = _createBounty();
        _warpSubmission();

        vm.expectRevert(BountyJudge.InvalidCommitment.selector);
        vm.prank(alice);
        judge.submitCommitment(bountyId, bytes32(0));
    }

    /// Case 10b: empty (0-byte) answer -> InvalidAnswerLength.
    function test_emptyAnswer_revertsInvalidAnswerLength() public {
        uint256 bountyId = _createBounty();
        // Commit the genuine hash of the empty answer so the length guard (not mismatch) is hit.
        bytes32 c = _commitment("", SALT, alice, bountyId);
        vm.prank(alice);
        judge.submitCommitment(bountyId, c);
        _warpReveal();

        vm.expectRevert(BountyJudge.InvalidAnswerLength.selector);
        vm.prank(alice);
        judge.revealAnswer(bountyId, "", SALT);
    }

    /// Case 10c: 4097-byte answer -> InvalidAnswerLength (upper boundary is 4096).
    function test_oversizedAnswer_4097Bytes_revertsInvalidAnswerLength() public {
        uint256 bountyId = _createBounty();

        // Build a 4097-byte ASCII answer.
        bytes memory big = new bytes(4097);
        for (uint256 i = 0; i < big.length; i++) {
            big[i] = bytes1("a");
        }
        string memory bigAnswer = string(big);

        // Commit its genuine hash so the length guard (not mismatch) is the failing check.
        bytes32 c = _commitment(bigAnswer, SALT, alice, bountyId);
        vm.prank(alice);
        judge.submitCommitment(bountyId, c);
        _warpReveal();

        vm.expectRevert(BountyJudge.InvalidAnswerLength.selector);
        vm.prank(alice);
        judge.revealAnswer(bountyId, bigAnswer, SALT);

        assertEq(judge.eligibleAnswerCount(bountyId), 0, "no eligible answer expected");
    }

    // ------------------------------------------------------------------
    // Case 11: No eligible answers (judgeAll with zero reveals) -> NoEligibleAnswers
    // ------------------------------------------------------------------

    function test_judgeAll_withZeroReveals_revertsNoEligibleAnswers() public {
        uint256 bountyId = _createBounty();
        _warpJudging();
        assertEq(judge.eligibleAnswerCount(bountyId), 0, "expected zero eligible answers");

        vm.expectRevert(BountyJudge.NoEligibleAnswers.selector);
        vm.prank(owner);
        judge.judgeAll(bountyId, hex"01");
    }

    // ------------------------------------------------------------------
    // Case 12: Finalize before judging -> JudgingNotComplete
    // ------------------------------------------------------------------

    function test_finalizeBeforeJudging_revertsJudgingNotComplete() public {
        uint256 bountyId = _bountyWithAliceCommitment();
        _warpReveal();
        vm.prank(alice);
        judge.revealAnswer(bountyId, ANSWER, SALT);
        _warpJudging();

        // judgeAll has NOT been called yet.
        vm.expectRevert(BountyJudge.JudgingNotComplete.selector);
        vm.prank(owner);
        judge.finalizeWinner(bountyId, 0);

        (bool recorded,,) = judge.getWinner(bountyId);
        assertFalse(recorded, "no winner should be recorded");
    }
}
