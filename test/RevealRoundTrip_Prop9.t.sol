// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title RevealRoundTripProp9Test
/// @notice Property-based test for the genuine committed-answer reveal round-trip.
// Feature: privacy-preserving-bounty-judge, Property 9: Reveal round-trip for the genuine committed answer
contract RevealRoundTripProp9Test is Test {
    BountyJudge internal judge;

    // Mirror of the contract event so we can assert it via vm.expectEmit.
    event AnswerRevealed(uint256 indexed bountyId, address indexed participant, uint256 index);

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 9: For any answer with UTF-8 byte length in [1, 4096], any salt, any
    ///         participant address, and any bountyId, if the participant commits
    ///         `keccak256(abi.encodePacked(answer, salt, participant, bountyId))` during
    ///         Submission_Phase and later calls `revealAnswer` during Reveal_Phase, the reveal
    ///         succeeds and the stored eligible answer at the assigned index equals the supplied
    ///         answer with the participant recorded as its owner.
    ///
    /// **Validates: Requirements 3.1, 3.2, 4.3**
    function testFuzz_genuineRevealRoundTrip(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        uint64 revealOffset,
        bytes calldata rawAnswer,
        bytes32 salt,
        address participant
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        // Build an answer whose UTF-8 byte length is constrained to [1, 4096]. The fuzzed bytes
        // are arbitrary octets, so the content naturally spans ASCII and multibyte UTF-8
        // sequences; we additionally seed guaranteed multibyte content so the property is always
        // exercised against non-ASCII input even when the fuzzer supplies a short/empty buffer.
        string memory answer = _buildAnswer(rawAnswer);
        uint256 answerLen = bytes(answer).length;
        assertGe(answerLen, 1, "answer length below 1");
        assertLe(answerLen, 4096, "answer length above 4096");

        // Create the bounty during Submission_Phase (submissionDeadline > creationTime holds).
        vm.warp(creationTime);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        // Compute the commitment exactly as the contract will recompute it on reveal, binding the
        // preimage to the participant address and bountyId (Req 4.2 binding; Req 3.1 hash form).
        bytes32 commitment = keccak256(abi.encodePacked(answer, salt, participant, bountyId));

        // Submit the commitment during Submission_Phase.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Submission),
            "bounty not in Submission phase at commit time"
        );
        vm.prank(participant);
        judge.submitCommitment(bountyId, commitment);

        // Warp into Reveal_Phase: a timestamp strictly after submissionDeadline and at/before
        // revealDeadline.
        uint256 revealTime = submissionDeadline + 1 + uint256(bound(revealOffset, 0, uint256(revOffset) - 1));
        vm.warp(revealTime);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Reveal),
            "bounty not in Reveal phase at reveal time"
        );

        // The reveal of the genuine committed answer succeeds and emits AnswerRevealed at index 0.
        vm.expectEmit(true, true, false, true);
        emit AnswerRevealed(bountyId, participant, 0);

        vm.prank(participant);
        judge.revealAnswer(bountyId, answer, salt);

        // Exactly one eligible answer is recorded.
        assertEq(judge.eligibleAnswerCount(bountyId), 1, "expected exactly one eligible answer");

        // The stored eligible answer at the assigned index equals the supplied answer, with the
        // participant recorded as its owner.
        (address storedParticipant, string memory storedAnswer) = judge.eligibleAnswerAt(bountyId, 0);
        assertEq(storedParticipant, participant, "stored participant mismatch");
        assertEq(
            keccak256(bytes(storedAnswer)),
            keccak256(bytes(answer)),
            "stored answer mismatch"
        );
    }

    /// @notice Construct a valid answer of byte length in [1, 4096] from fuzzed bytes, always
    ///         including guaranteed multibyte UTF-8 content (e.g. "✓€𝟙") so the round-trip is
    ///         exercised against non-ASCII input even for short fuzzer buffers.
    function _buildAnswer(bytes calldata rawAnswer) internal pure returns (string memory) {
        // A small fixed multibyte UTF-8 prefix: U+2713 (✓, 3 bytes), U+20AC (€, 3 bytes),
        // U+1D7D9 (𝟙, 4 bytes) => 10 bytes total.
        bytes memory multibyte = hex"e29c93e282acf09d9f99";

        // Cap the fuzzed portion so the combined length stays within 4096 bytes.
        uint256 maxFuzz = 4096 - multibyte.length;
        uint256 take = rawAnswer.length;
        if (take > maxFuzz) {
            take = maxFuzz;
        }

        bytes memory combined = new bytes(multibyte.length + take);
        for (uint256 i = 0; i < multibyte.length; i++) {
            combined[i] = multibyte[i];
        }
        for (uint256 j = 0; j < take; j++) {
            combined[multibyte.length + j] = rawAnswer[j];
        }
        return string(combined);
    }
}
