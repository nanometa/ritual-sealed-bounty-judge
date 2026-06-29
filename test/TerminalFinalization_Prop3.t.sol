// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BountyJudge} from "../src/BountyJudge.sol";

/// @title TerminalFinalizationProp3Test
/// @notice Property-based test that Finalization is a terminal phase.
// Feature: privacy-preserving-bounty-judge, Property 3: Finalization is terminal
contract TerminalFinalizationProp3Test is Test {
    BountyJudge internal judge;

    function setUp() public {
        judge = new BountyJudge();
    }

    /// @notice Property 3: For any bounty that has had a winner recorded, `getPhase` returns
    ///         Finalization for every subsequent read regardless of the current block timestamp.
    ///
    /// The test drives one bounty all the way through its lifecycle: the owner creates it, a
    /// fuzzed number of distinct participants commit + reveal genuine answers, the owner judges
    /// the full eligible set, and the owner finalizes a fuzzed (in-range) winner index. Once the
    /// winner is recorded the bounty must report Finalization permanently. We then fuzz a target
    /// timestamp `t` spanning values far in the past, around both deadlines, and far in the future,
    /// warp to it, and assert `getPhase == Finalization` each time.
    ///
    /// **Validates: Requirements 1.5, 6.2**
    function testFuzz_finalizationIsTerminal(
        uint64 creationTime,
        uint64 subOffset,
        uint64 revOffset,
        uint8 nRaw,
        uint256 winnerSeed,
        bytes calldata llmInput,
        bytes32 saltSeed,
        uint64 t
    ) public {
        // Bound creation time and offsets well below uint64 max so deadlines never overflow.
        creationTime = uint64(bound(creationTime, 1, 1_000_000_000));
        subOffset = uint64(bound(subOffset, 1, 1_000_000_000));
        revOffset = uint64(bound(revOffset, 1, 1_000_000_000));

        // Fuzz the eligible set size n in [1, 8] so finalizeWinner always has at least one entry.
        uint256 n = uint256(bound(nRaw, 1, 8));

        uint256 submissionDeadline = uint256(creationTime) + uint256(subOffset);
        uint256 revealDeadline = submissionDeadline + uint256(revOffset);

        address owner = address(0xB0B);

        // ----- Submission_Phase: owner creates the bounty, participants commit -----
        vm.warp(creationTime);
        vm.prank(owner);
        uint256 bountyId = judge.createBounty(submissionDeadline, revealDeadline, "ipfs://metadata");

        for (uint256 i = 0; i < n; i++) {
            address participant = _participant(i, bountyId);
            string memory answer = _answerFor(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));
            bytes32 commitment = keccak256(abi.encodePacked(answer, salt, participant, bountyId));

            vm.prank(participant);
            judge.submitCommitment(bountyId, commitment);
        }

        // ----- Reveal_Phase: every participant reveals genuinely so all n become eligible -----
        vm.warp(submissionDeadline + 1);
        for (uint256 i = 0; i < n; i++) {
            address participant = _participant(i, bountyId);
            string memory answer = _answerFor(i);
            bytes32 salt = keccak256(abi.encodePacked(saltSeed, i));

            vm.prank(participant);
            judge.revealAnswer(bountyId, answer, salt);
        }
        assertEq(judge.eligibleAnswerCount(bountyId), n, "unexpected eligible answer count");

        // ----- Judging_Phase: owner judges, then finalizes an in-range winner -----
        vm.warp(revealDeadline + 1);
        vm.prank(owner);
        judge.judgeAll(bountyId, llmInput);

        uint256 winnerIndex = bound(winnerSeed, 0, n - 1);
        vm.prank(owner);
        judge.finalizeWinner(bountyId, winnerIndex);

        // A winner is now recorded: the bounty must be in Finalization immediately.
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Finalization),
            "bounty not in Finalization right after finalizeWinner"
        );

        // ----- Terminal check: phase stays Finalization for ANY timestamp -----
        // Sample t across a wide range: 0 (far past), around both deadlines, and far in the future.
        t = uint64(bound(t, 0, type(uint64).max));
        vm.warp(t);
        assertEq(
            uint256(judge.getPhase(bountyId)),
            uint256(BountyJudge.Phase.Finalization),
            "finalization not terminal: phase changed at fuzzed timestamp"
        );

        // Spot-check additional well-chosen timestamps (past, at/around deadlines, far future) to
        // ensure terminality holds regardless of where the clock lands relative to the deadlines.
        uint64[6] memory probes = [
            uint64(0),
            creationTime,
            uint64(submissionDeadline),
            uint64(revealDeadline),
            uint64(revealDeadline + 1),
            type(uint64).max
        ];
        for (uint256 i = 0; i < probes.length; i++) {
            vm.warp(probes[i]);
            assertEq(
                uint256(judge.getPhase(bountyId)),
                uint256(BountyJudge.Phase.Finalization),
                "finalization not terminal at probed timestamp"
            );
        }
    }

    /// @dev Deterministic distinct participant address for index `i` on a given bounty.
    function _participant(uint256 i, uint256 bountyId) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encodePacked("participant", i, bountyId)))));
    }

    /// @dev Produce a distinct, valid (1..4096 byte) answer for participant index `i`. Since n is
    ///      bounded to [1, 8], a single ASCII digit suffix yields distinct answers per index.
    function _answerFor(uint256 i) internal pure returns (string memory) {
        return string(abi.encodePacked("answer-", bytes1(uint8(48 + i))));
    }
}
