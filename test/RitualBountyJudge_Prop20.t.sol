// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {RitualBountyJudge, ITEEServiceRegistry, StorageRef} from "../src/RitualBountyJudge.sol";

/// @notice Mock standing in for the LLM precompile at 0x0802. Deployed normally then `vm.etch`-ed
///         onto the precompile address so we can both (a) inspect the exact request calldata the
///         contract builds (model pinning, single batched call) and (b) return a configurable async
///         envelope. The contract calls the precompile with a raw `abi.encode(...)` payload (no
///         function selector), so that traffic lands in `fallback` while the typed setter/getters
///         below stay reachable via their selectors.
contract MockLLMPrecompile {
    bytes public lastRequest;
    uint256 public callCount;
    bytes internal response;

    /// @notice Configure the raw bytes the precompile returns for the next inference call.
    function setResponse(bytes calldata r) external {
        response = r;
    }

    fallback(bytes calldata input) external returns (bytes memory) {
        lastRequest = input;
        callCount += 1;
        return response;
    }
}

/// @title RitualBountyJudgeProp20Test
/// @notice Mock-based tests for the Advanced Track `0x0802` LLM judging flow.
/// @dev Validates: Requirements 11.4, 11.1, 11.2, 11.3, 10.1, 10.2, 10.4, 10.5
contract RitualBountyJudgeProp20Test is Test {
    // Mirror the system addresses / constants the contract pins internally.
    address internal constant LLM_PRECOMPILE = 0x0000000000000000000000000000000000000802;
    address internal constant TEE_SERVICE_REGISTRY = 0x9644e8562cE0Fe12b4deeC4163c064A8862Bf47F;
    uint8 internal constant CAPABILITY_LLM = 1;
    string internal constant JUDGING_MODEL = "zai-org/GLM-4.7-FP8";

    RitualBountyJudge internal judge;
    MockLLMPrecompile internal precompile;

    address internal owner = address(0xB0B);
    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B2);
    address internal carol = address(0xCA401);

    // A non-zero TEE executor address the mocked registry will hand back.
    address internal constant EXECUTOR = address(0xE7EC);

    uint64 internal deadline;

    event Judged(uint256 indexed bountyId, uint256 winnerIndex, address indexed winner);
    event JudgingErrored(uint256 indexed bountyId, string errorMessage);

    function setUp() public {
        // Anchor the clock somewhere non-trivial.
        vm.warp(1_000_000);
        deadline = uint64(block.timestamp + 1000);

        judge = new RitualBountyJudge();

        // Stand up the mock precompile at 0x0802.
        MockLLMPrecompile impl = new MockLLMPrecompile();
        vm.etch(LLM_PRECOMPILE, address(impl).code);
        precompile = MockLLMPrecompile(LLM_PRECOMPILE);

        // The TEEServiceRegistry always returns one valid LLM-capable executor.
        _mockRegistryWithValidExecutor();
    }

    // ---------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------

    /// @notice Mock `getServicesByCapability` to return a single valid LLM executor node.
    function _mockRegistryWithValidExecutor() internal {
        ITEEServiceRegistry.TEEServiceNode memory node = ITEEServiceRegistry.TEEServiceNode({
            paymentAddress: address(0xDEAD),
            teeAddress: EXECUTOR,
            teeType: 1,
            publicKey: hex"0011",
            endpoint: "https://tee.example",
            certPubKeyHash: keccak256("cert"),
            capability: CAPABILITY_LLM
        });

        ITEEServiceRegistry.TEEServiceContext[] memory ctxs = new ITEEServiceRegistry.TEEServiceContext[](1);
        ctxs[0] = ITEEServiceRegistry.TEEServiceContext({node: node, isValid: true, workloadId: bytes32(uint256(1))});

        vm.mockCall(
            TEE_SERVICE_REGISTRY,
            abi.encodeWithSelector(ITEEServiceRegistry.getServicesByCapability.selector),
            abi.encode(ctxs)
        );
    }

    /// @notice Build the raw async envelope the precompile returns:
    ///         `abi.encode(bytes simmedInput, bytes actualOutput)` where
    ///         `actualOutput = abi.encode(bool hasError, bytes completionData, bytes modelMetadata,
    ///         string errorMessage, StorageRef updatedConvoHistory)`.
    function _envelope(bool hasError, uint256 winnerIndex, string memory errorMessage)
        internal
        pure
        returns (bytes memory)
    {
        bytes memory completionData = hasError ? bytes("") : abi.encode(winnerIndex);
        bytes memory actualOutput = abi.encode(
            hasError,
            completionData,
            bytes(""), // modelMetadata
            errorMessage,
            StorageRef({platform: "", path: "", keyRef: ""})
        );
        return abi.encode(bytes("simmed-input"), actualOutput);
    }

    /// @notice Create a bounty owned by `owner` and submit `n` encrypted blobs from distinct addrs.
    function _createWithSubmissions(uint256 n) internal returns (uint256 bountyId) {
        vm.prank(owner);
        bountyId = judge.createBounty(deadline, "ipfs://criteria");

        address[3] memory parts = [alice, bob, carol];
        for (uint256 i = 0; i < n; i++) {
            vm.prank(parts[i]);
            judge.submitEncrypted(bountyId, abi.encodePacked("cipher-", i));
        }
    }

    /// @notice Move into Judging_Phase (after the submission deadline).
    function _enterJudging() internal {
        vm.warp(uint256(deadline) + 1);
    }

    // ---------------------------------------------------------------------
    // Property 20: Errored judging never records a winner (Advanced Track)
    // ---------------------------------------------------------------------

    // Feature: privacy-preserving-bounty-judge, Property 20: Errored judging never records a winner (Advanced Track)
    /// @notice For any `0x0802` response envelope whose `hasError` is true, regardless of the
    ///         freeform `errorMessage` contents, judging records NO winner and does not revert
    ///         from recording.
    /// **Validates: Requirements 11.4**
    function testFuzz_erroredJudgingNeverRecordsWinner(string calldata errorMessage, uint256 winnerNoise) public {
        uint256 bountyId = _createWithSubmissions(3);
        _enterJudging();

        // hasError = true with a fuzzed error string; completionData/winnerNoise must be ignored.
        precompile.setResponse(_envelope(true, winnerNoise, errorMessage));

        // Must surface the error rather than recording a winner.
        vm.expectEmit(true, false, false, true);
        emit JudgingErrored(bountyId, errorMessage);

        vm.prank(owner);
        judge.judgeAll(bountyId); // must NOT revert from recording

        (bool decided, uint256 winnerIndex) = judge.getJudgingResult(bountyId);
        assertFalse(decided, "errored judging recorded a winner");
        assertEq(winnerIndex, 0, "errored judging mutated winnerIndex");
    }

    // ---------------------------------------------------------------------
    // Happy path: hasError = false with an in-range winner records the winner.
    // **Validates: Requirements 11.5**
    // ---------------------------------------------------------------------

    function test_validJudgingRecordsWinner() public {
        uint256 bountyId = _createWithSubmissions(3);
        _enterJudging();

        uint256 expectedIndex = 1; // bob
        precompile.setResponse(_envelope(false, expectedIndex, ""));

        vm.expectEmit(true, false, true, true);
        emit Judged(bountyId, expectedIndex, bob);

        vm.prank(owner);
        judge.judgeAll(bountyId);

        (bool decided, uint256 winnerIndex) = judge.getJudgingResult(bountyId);
        assertTrue(decided, "valid judging did not record a winner");
        assertEq(winnerIndex, expectedIndex, "wrong winner index recorded");
    }

    // ---------------------------------------------------------------------
    // Malformed precompile response -> clean rejection, no winner (robustness).
    // ---------------------------------------------------------------------

    /// @notice A precompile response that is not a valid async envelope must be rejected cleanly
    ///         (custom error, no low-level decode panic) and record no winner. Exercises the
    ///         try/catch decode boundary in the judging path.
    function test_malformedPrecompileResponse_rejectsWithoutRecordingWinner() public {
        uint256 bountyId = _createWithSubmissions(2);
        _enterJudging();

        // Not decodable as abi.encode(bytes, bytes): forces the decode boundary to fall back.
        precompile.setResponse(hex"deadbeef");

        vm.prank(owner);
        vm.expectRevert(RitualBountyJudge.MalformedJudgingResult.selector);
        judge.judgeAll(bountyId);

        (bool decided, uint256 winnerIndex) = judge.getJudgingResult(bountyId);
        assertFalse(decided, "malformed response recorded a winner");
        assertEq(winnerIndex, 0, "malformed response mutated winnerIndex");
    }

    // ---------------------------------------------------------------------
    // Single batched call per judgeAll (Req 11.1, 11.2).
    // ---------------------------------------------------------------------

    function test_singleBatchedPrecompileCallPerJudgeAll() public {
        uint256 bountyId = _createWithSubmissions(3);
        _enterJudging();
        precompile.setResponse(_envelope(false, 0, ""));

        // Exactly one call to 0x0802 for the whole batch (not one per submission). The mock's
        // fallback counter only increments on the contract's raw precompile call, so reading it
        // afterwards gives a precise count for the batched judging request.
        vm.prank(owner);
        judge.judgeAll(bountyId);

        assertEq(precompile.callCount(), 1, "expected exactly one batched 0x0802 call");
    }

    // ---------------------------------------------------------------------
    // Model pinning to zai-org/GLM-4.7-FP8 (Req 11.3).
    // ---------------------------------------------------------------------

    function test_modelPinnedToGlm() public {
        uint256 bountyId = _createWithSubmissions(2);
        _enterJudging();
        precompile.setResponse(_envelope(false, 0, ""));

        vm.prank(owner);
        judge.judgeAll(bountyId);

        // Decode the leading fields of the captured request. Field order per _buildLLMRequest:
        // (executor, encryptedSecrets, ttl, secretSignatures, userPublicKey, messagesJson, model, ...)
        bytes memory request = precompile.lastRequest();
        (
            address executor,
            , // encryptedSecrets
            , // ttl
            , // secretSignatures
            , // userPublicKey
            , // messagesJson
            string memory model
        ) = abi.decode(request, (address, bytes[], uint256, bytes[], bytes, string, string));

        assertEq(model, JUDGING_MODEL, "judging model not pinned to zai-org/GLM-4.7-FP8");
        assertEq(executor, EXECUTOR, "executor not taken from the LLM-capability registry");
    }

    // ---------------------------------------------------------------------
    // Executor selection from the capability-LLM registry, no Infernet path (Req 10.4, 10.5).
    // ---------------------------------------------------------------------

    function test_executorSelectedFromLlmCapabilityRegistry() public {
        uint256 bountyId = _createWithSubmissions(2);
        _enterJudging();
        precompile.setResponse(_envelope(false, 0, ""));

        // The registry MUST be consulted with the LLM capability (1) and validity checking.
        // This is the only inference-executor selection path; no deprecated Infernet lookup exists.
        vm.expectCall(
            TEE_SERVICE_REGISTRY,
            abi.encodeWithSelector(ITEEServiceRegistry.getServicesByCapability.selector, CAPABILITY_LLM, true)
        );

        vm.prank(owner);
        judge.judgeAll(bountyId);
    }

    /// @notice With no valid LLM executor available, judging cannot proceed (capability gating).
    function test_revertsWhenNoLlmExecutorAvailable() public {
        uint256 bountyId = _createWithSubmissions(2);
        _enterJudging();

        // Registry returns an empty executor set.
        ITEEServiceRegistry.TEEServiceContext[] memory empty = new ITEEServiceRegistry.TEEServiceContext[](0);
        vm.mockCall(
            TEE_SERVICE_REGISTRY,
            abi.encodeWithSelector(ITEEServiceRegistry.getServicesByCapability.selector),
            abi.encode(empty)
        );

        vm.prank(owner);
        vm.expectRevert(RitualBountyJudge.NoExecutorAvailable.selector);
        judge.judgeAll(bountyId);
    }

    // ---------------------------------------------------------------------
    // No plaintext is exposed before judging (Req 10.1, 10.2).
    // ---------------------------------------------------------------------

    function test_noPlaintextExposedBeforeJudging() public {
        uint256 bountyId = _createWithSubmissions(3);

        // Before judging: the only submission data the contract exposes is opaque ciphertext,
        // returned exactly as submitted. There is no plaintext getter.
        for (uint256 i = 0; i < 3; i++) {
            (, bytes memory ciphertext) = judge.encryptedSubmissionAt(bountyId, i);
            assertEq(ciphertext, abi.encodePacked("cipher-", i), "stored blob differs from submitted ciphertext");
        }

        // No judging result is available pre-judging.
        (bool decided,) = judge.getJudgingResult(bountyId);
        assertFalse(decided, "judging result available before judging");

        assertEq(judge.submissionCount(bountyId), 3, "unexpected submission count");
    }
}
