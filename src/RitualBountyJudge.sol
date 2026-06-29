// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title ITEEServiceRegistry - minimal interface for Ritual's TEE service registry.
/// @notice Used to select a TEE executor by capability. Only the fields consumed by this
///         contract are declared. The canonical registry lives at
///         `0x9644e8562cE0Fe12b4deeC4163c064A8862Bf47F` on Ritual Chain (chain id 1979).
interface ITEEServiceRegistry {
    struct TEEServiceNode {
        address paymentAddress;
        address teeAddress;
        uint8 teeType;
        bytes publicKey;
        string endpoint;
        bytes32 certPubKeyHash;
        uint8 capability;
    }

    struct TEEServiceContext {
        TEEServiceNode node;
        bool isValid;
        bytes32 workloadId;
    }

    function getServicesByCapability(uint8 capability, bool checkValidity)
        external
        view
        returns (TEEServiceContext[] memory);
}

/// @notice DA storage reference tuple `(platform, path, key_ref)` used by the LLM precompile's
///         `updatedConvoHistory` response field. Declared as a named struct so it can be used as a
///         type argument to `abi.decode`.
struct StorageRef {
    string platform;
    string path;
    string keyRef;
}

/// @title RitualBountyJudge - TEE-backed hidden-submission bounty judge (Advanced Track, design-level)
/// @notice Mirrors the Required Track lifecycle but removes the public reveal step. Participants
///         submit their answer only as an opaque ECIES-encrypted blob (ciphertext to the TEE
///         executor public key); plaintext never exists on-chain. At judging time the owner makes
///         a single batched call to the LLM precompile at `0x0802`, whose TEE executor decrypts the
///         submissions inside the enclave, assembles one batched prompt, runs inference against the
///         pinned model, and returns a result envelope. The contract checks the envelope `hasError`
///         field first and only parses `completionData` when there is no error, then validates the
///         parsed winner index against the eligible submission count before recording it.
/// @dev This is a design-level contract for the Advanced Track. It is exercised with mock-based
///      tests (`vm.mockCall`) rather than a live Ritual node.
contract RitualBountyJudge {
    // ---------------------------------------------------------------------
    // Ritual system addresses & constants
    // ---------------------------------------------------------------------

    /// @notice LLM inference precompile (short-running async). Single batched judging call target.
    address internal constant LLM_PRECOMPILE = 0x0000000000000000000000000000000000000802;

    /// @notice TEEServiceRegistry used to select an executor by capability.
    address internal constant TEE_SERVICE_REGISTRY = 0x9644e8562cE0Fe12b4deeC4163c064A8862Bf47F;

    /// @notice Capability index for LLM-capable executors (Capability.LLM == 1). The deprecated
    ///         Infernet system is never used for any inference step (Req 10.5).
    uint8 internal constant CAPABILITY_LLM = 1;

    /// @notice The judging model is pinned for the Advanced Track (Req 11.3).
    string internal constant JUDGING_MODEL = "zai-org/GLM-4.7-FP8";

    /// @notice Blocks until the async commitment expires.
    uint256 internal constant LLM_TTL = 300;

    /// @notice Output token budget. GLM-4.7-FP8 is a reasoning model; 4096 is the safe baseline.
    int256 internal constant MAX_COMPLETION_TOKENS = 4096;

    // ---------------------------------------------------------------------
    // Lifecycle
    // ---------------------------------------------------------------------

    /// @notice Advanced Track phases. There is no Reveal phase: encrypted submissions stay hidden
    ///         until they are decrypted inside the TEE during judging.
    enum Phase {
        Submission,
        Judging,
        Finalization
    }

    // ---------------------------------------------------------------------
    // Data models
    // ---------------------------------------------------------------------

    /// @notice Per-bounty state. Phase is derived from `submissionDeadline` plus `decided`.
    struct Bounty {
        address owner; // creator; authorized for judgeAll
        uint64 submissionDeadline; // unix seconds; submission/judging boundary
        bool exists; // distinguishes created bounties from zero-value slots
        bool decided; // set when a judging result is recorded; drives terminal Finalization
        uint256 winnerIndex; // index of the winning submission once decided
        address winner; // resolved participant address once decided
    }

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------

    /// @notice Sequential id assigned to the next created bounty.
    uint256 public nextBountyId;

    /// @notice Bounty registry: bountyId => Bounty.
    mapping(uint256 => Bounty) internal bounties;

    /// @notice Opaque encrypted submissions per bounty (ECIES ciphertext blobs only, no plaintext).
    ///         Index is canonical and maps a winnerIndex back to a submitter.
    mapping(uint256 => bytes[]) internal encryptedSubmissions;

    /// @notice Submitter address for each encrypted submission, parallel to `encryptedSubmissions`.
    mapping(uint256 => address[]) internal submitters;

    /// @notice One submission per participant per bounty.
    mapping(uint256 => mapping(address => bool)) internal hasSubmitted;

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------

    event BountyCreated(uint256 indexed bountyId, address indexed owner, uint64 submissionDeadline);
    event EncryptedSubmitted(uint256 indexed bountyId, address indexed participant, uint256 index);
    event Judged(uint256 indexed bountyId, uint256 winnerIndex, address indexed winner);
    event JudgingErrored(uint256 indexed bountyId, string errorMessage);

    // ---------------------------------------------------------------------
    // Custom errors
    // ---------------------------------------------------------------------

    error BountyDoesNotExist();
    error SubmissionNotAfterCreation();
    error NotOwner();
    error NotSubmissionPhase();
    error NotJudgingPhase();
    error InvalidSubmission();
    error SubmissionAlreadyExists();
    error NoEligibleSubmissions();
    error AlreadyJudged();
    error NoExecutorAvailable();
    error PrecompileCallFailed();
    error MalformedJudgingResult();

    // ---------------------------------------------------------------------
    // Modifiers
    // ---------------------------------------------------------------------

    /// @notice Reverts if `id` does not refer to a created bounty.
    modifier bountyExists(uint256 id) {
        if (id >= nextBountyId || !bounties[id].exists) revert BountyDoesNotExist();
        _;
    }

    /// @notice Reverts if the caller is not the recorded owner of bounty `id`.
    modifier onlyOwner(uint256 id) {
        if (msg.sender != bounties[id].owner) revert NotOwner();
        _;
    }

    // ---------------------------------------------------------------------
    // Phase derivation
    // ---------------------------------------------------------------------

    /// @notice Derive the current phase of a bounty as a pure function of recorded state and the
    ///         block timestamp. Finalization is terminal and checked first.
    /// @dev Assumes the bounty exists; callers guard with `bountyExists`.
    function _phase(uint256 id) internal view returns (Phase) {
        Bounty storage b = bounties[id];
        if (b.decided) return Phase.Finalization;
        if (block.timestamp <= b.submissionDeadline) return Phase.Submission;
        return Phase.Judging;
    }

    // ---------------------------------------------------------------------
    // Creation
    // ---------------------------------------------------------------------

    /// @notice Create a new Advanced Track bounty with a submission window.
    /// @param submissionDeadline Unix seconds; must be strictly after the creation timestamp.
    /// @param metadataURI Off-chain pointer to the bounty description/criteria (not stored on-chain).
    /// @return bountyId The sequential id assigned to the created bounty.
    function createBounty(uint256 submissionDeadline, string calldata metadataURI)
        external
        returns (uint256 bountyId)
    {
        if (submissionDeadline <= block.timestamp) revert SubmissionNotAfterCreation();

        // metadataURI is an off-chain reference; surfaced via calldata/logs but not stored.
        metadataURI;

        bountyId = nextBountyId++;

        Bounty storage b = bounties[bountyId];
        b.owner = msg.sender;
        b.submissionDeadline = uint64(submissionDeadline);
        b.exists = true;

        emit BountyCreated(bountyId, msg.sender, uint64(submissionDeadline));
    }

    // ---------------------------------------------------------------------
    // Participant action: encrypted submission
    // ---------------------------------------------------------------------

    /// @notice Submit an answer as an opaque ECIES-encrypted blob during Submission_Phase.
    /// @dev The contract stores only ciphertext; it never decrypts and never exposes plaintext.
    ///      Plaintext only ever exists inside the TEE during judging (Req 10.1, 10.2).
    /// @param bountyId The bounty being entered.
    /// @param encryptedSubmission ECIES ciphertext encrypted to the TEE executor public key.
    function submitEncrypted(uint256 bountyId, bytes calldata encryptedSubmission)
        external
        bountyExists(bountyId)
    {
        if (_phase(bountyId) != Phase.Submission) revert NotSubmissionPhase();
        if (encryptedSubmission.length == 0) revert InvalidSubmission();
        if (hasSubmitted[bountyId][msg.sender]) revert SubmissionAlreadyExists();

        hasSubmitted[bountyId][msg.sender] = true;
        encryptedSubmissions[bountyId].push(encryptedSubmission);
        submitters[bountyId].push(msg.sender);

        emit EncryptedSubmitted(bountyId, msg.sender, encryptedSubmissions[bountyId].length - 1);
    }

    // ---------------------------------------------------------------------
    // Owner action: single batched LLM judging
    // ---------------------------------------------------------------------

    /// @notice Judge every eligible encrypted submission in a single batched `0x0802` call.
    /// @dev Selects an LLM-capable executor from the TEEServiceRegistry (capability 1), assembles
    ///      one batched request carrying all ciphertext blobs (decrypted inside the TEE), and pins
    ///      the model to `zai-org/GLM-4.7-FP8`. The response envelope is decoded with `hasError`
    ///      checked first; `completionData` is only parsed when `hasError == false`. A parsed
    ///      winner index is validated against the eligible count before being recorded. When the
    ///      envelope reports an error, judging is a no-op for winner selection and the freeform
    ///      `errorMessage` is surfaced (Req 11.4 / Property 20).
    /// @param bountyId The bounty to judge.
    function judgeAll(uint256 bountyId) external bountyExists(bountyId) onlyOwner(bountyId) {
        if (_phase(bountyId) != Phase.Judging) revert NotJudgingPhase();

        Bounty storage b = bounties[bountyId];
        if (b.decided) revert AlreadyJudged();

        uint256 count = encryptedSubmissions[bountyId].length;
        if (count == 0) revert NoEligibleSubmissions();

        // Single batched call to 0x0802 (Req 11.1, 11.2): select an LLM-capable executor, send all
        // ciphertext blobs to be decrypted in the TEE, and decode the response envelope checking
        // `hasError` first. Parsing is delegated to keep this frame shallow.
        (bool hasError, string memory errorMessage, bool valid, uint256 winnerIndex) = _runJudging(bountyId);

        if (hasError) {
            // No-op for winner selection; surface the freeform error (Req 11.4 / Property 20).
            emit JudgingErrored(bountyId, errorMessage);
            return;
        }

        // Defend against malformed / out-of-range results before recording (Req 11.5).
        if (!valid || winnerIndex >= count) revert MalformedJudgingResult();

        b.decided = true;
        b.winnerIndex = winnerIndex;
        b.winner = submitters[bountyId][winnerIndex];

        emit Judged(bountyId, winnerIndex, b.winner);
    }

    /// @notice Perform the single batched `0x0802` judging call and decode its envelope.
    /// @dev Kept separate from `judgeAll` to keep stack depth manageable. Selects the executor,
    ///      builds one batched request pinned to `zai-org/GLM-4.7-FP8`, invokes the precompile
    ///      exactly once via `_invokeLlmPrecompile`, then decodes the response behind a try/catch
    ///      self-call boundary so a malformed precompile payload becomes a rejected result rather
    ///      than a raw decode panic. `completionData` is only parsed when `hasError == false`.
    function _runJudging(uint256 bountyId)
        internal
        returns (bool hasError, string memory errorMessage, bool valid, uint256 winnerIndex)
    {
        uint256 count = encryptedSubmissions[bountyId].length;

        // Select a valid LLM-capable executor (no deprecated Infernet path; Req 10.4, 10.5).
        address executor = _selectExecutor();

        // Build exactly one batched precompile request covering all eligible submissions, then make
        // the single `0x0802` call. The raw async envelope is returned undecoded so the decode can
        // sit behind the try/catch boundary below.
        bytes memory request = _buildLLMRequest(executor, bountyId, count);
        bytes memory raw = _invokeLlmPrecompile(request);

        // Decode the response behind a self-call boundary. Per the LLM skill, a malformed precompile
        // response should fall back to a non-result instead of panicking, so any decode failure is
        // caught and reported as invalid; the caller then rejects it without recording a winner.
        // `hasError` is always inspected before any completion parsing.
        try this.decodeLlmEnvelope(raw) returns (bool he, bytes memory completionData, string memory em) {
            if (he) {
                return (true, em, false, 0);
            }
            (valid, winnerIndex) = _extractWinnerIndex(completionData);
            return (false, "", valid, winnerIndex);
        } catch {
            return (false, "", false, 0);
        }
    }

    /// @notice Make the single `0x0802` precompile call, returning the raw async envelope undecoded.
    /// @dev The short-running async precompiles (HTTP `0x0801`, LLM `0x0802`, DKMS `0x081B`) return
    ///      `abi.encode(bytes simmedInput, bytes actualOutput)`. A low-level `call` is used so a
    ///      transport failure surfaces as a clear `PrecompileCallFailed` rather than an opaque
    ///      bubbled revert. Decoding is deferred to `decodeLlmEnvelope` so it can run behind a
    ///      try/catch boundary. This is the contract's only precompile call site.
    function _invokeLlmPrecompile(bytes memory request) internal returns (bytes memory raw) {
        bool ok;
        (ok, raw) = LLM_PRECOMPILE.call(request);
        if (!ok) revert PrecompileCallFailed();
    }

    /// @notice Unwrap the short-running async envelope and decode the inner LLM response envelope.
    /// @dev `external` so the judging flow can wrap it in try/catch and treat any malformed
    ///      precompile output as a non-result rather than a raw decode panic (matching the LLM
    ///      skill's "minimum-viable-shape / fall back" guidance). Unwraps
    ///      `(bytes simmedInput, bytes actualOutput)`, then decodes the response envelope
    ///      `(bool hasError, bytes completionData, bytes modelMetadata, string errorMessage,
    ///       StorageRef updatedConvoHistory)`. Returns `hasError` first; the caller inspects it
    ///      before parsing `completionData`.
    function decodeLlmEnvelope(bytes calldata raw)
        external
        pure
        returns (bool hasError, bytes memory completionData, string memory errorMessage)
    {
        (, bytes memory actualOutput) = abi.decode(raw, (bytes, bytes));
        (hasError, completionData,, errorMessage,) =
            abi.decode(actualOutput, (bool, bytes, bytes, string, StorageRef));
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    /// @notice Return the recorded judging result for a bounty.
    /// @return decided True once a valid judging result has been recorded.
    /// @return winnerIndex The winning submission index (meaningful only when `decided` is true).
    function getJudgingResult(uint256 bountyId)
        external
        view
        bountyExists(bountyId)
        returns (bool decided, uint256 winnerIndex)
    {
        Bounty storage b = bounties[bountyId];
        return (b.decided, b.winnerIndex);
    }

    /// @notice Return the current derived phase of a bounty.
    function getPhase(uint256 bountyId) external view bountyExists(bountyId) returns (Phase) {
        return _phase(bountyId);
    }

    /// @notice Number of eligible encrypted submissions for a bounty.
    function submissionCount(uint256 bountyId) external view bountyExists(bountyId) returns (uint256) {
        return encryptedSubmissions[bountyId].length;
    }

    /// @notice Return the opaque encrypted submission at `index`. This is ciphertext only; no
    ///         plaintext is ever returned by any function before (or after) judging.
    function encryptedSubmissionAt(uint256 bountyId, uint256 index)
        external
        view
        bountyExists(bountyId)
        returns (address participant, bytes memory ciphertext)
    {
        return (submitters[bountyId][index], encryptedSubmissions[bountyId][index]);
    }

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    /// @notice Select a valid LLM-capable executor from the TEEServiceRegistry.
    /// @dev Uses capability `LLM = 1` with validity checking; returns the first valid node's TEE
    ///      address. Reverts if no valid executor is available. The deprecated Infernet system is
    ///      never consulted (Req 10.4, 10.5).
    function _selectExecutor() internal view returns (address) {
        ITEEServiceRegistry.TEEServiceContext[] memory services =
            ITEEServiceRegistry(TEE_SERVICE_REGISTRY).getServicesByCapability(CAPABILITY_LLM, true);

        for (uint256 i = 0; i < services.length; i++) {
            if (services[i].isValid && services[i].node.teeAddress != address(0)) {
                return services[i].node.teeAddress;
            }
        }
        revert NoExecutorAvailable();
    }

    /// @notice Build the single 30-field `0x0802` request that judges all submissions at once.
    /// @dev The model is pinned to `zai-org/GLM-4.7-FP8`. All ciphertext blobs are carried in the
    ///      request's encrypted-secrets array so the TEE executor can decrypt and assemble one
    ///      batched prompt inside the enclave. `convoHistory` is the empty StorageRef tuple.
    function _buildLLMRequest(address executor, uint256 bountyId, uint256 count)
        internal
        view
        returns (bytes memory)
    {
        bytes[] memory encryptedSecrets = encryptedSubmissions[bountyId];

        string memory messagesJson = _buildBatchedPrompt(count);

        return abi.encode(
            executor, // executor (TEE node from registry, capability LLM = 1)
            encryptedSecrets, // encryptedSecrets: all ciphertext submissions, decrypted in the TEE
            LLM_TTL, // ttl
            new bytes[](0), // secretSignatures
            bytes(""), // userPublicKey
            messagesJson, // messagesJson: single batched judging prompt
            JUDGING_MODEL, // model: pinned zai-org/GLM-4.7-FP8 (Req 11.3)
            int256(0), // frequencyPenalty
            "", // logitBiasJson
            false, // logprobs
            MAX_COMPLETION_TOKENS, // maxCompletionTokens
            "", // metadataJson
            "", // modalitiesJson
            uint256(1), // n
            true, // parallelToolCalls
            int256(0), // presencePenalty
            "medium", // reasoningEffort
            bytes(""), // responseFormatData
            int256(-1), // seed (null)
            "auto", // serviceTier
            "", // stopJson
            false, // stream
            int256(0), // temperature (deterministic judging)
            bytes(""), // toolChoiceData
            bytes(""), // toolsData
            int256(-1), // topLogprobs (null)
            int256(1000), // topP (1.0 x 1000)
            "", // user
            false, // piiEnabled
            StorageRef("", "", "") // convoHistory: empty (string,string,string) tuple per the LLM skill
        );
    }

    /// @notice Assemble the batched judging prompt that asks the TEE-side judge to evaluate all
    ///         decrypted submissions together and return the winning index.
    function _buildBatchedPrompt(uint256 count) internal pure returns (string memory) {
        return string(
            abi.encodePacked(
                "[",
                "{\"role\":\"system\",\"content\":\"You are an impartial bounty judge. ",
                "Evaluate all submissions provided by the trusted execution environment and ",
                "select the single best one. Respond only with the zero-based index of the winner.\"},",
                "{\"role\":\"user\",\"content\":\"There are ",
                _toString(count),
                " decrypted submissions to judge. Return the index of the best submission.\"}",
                "]"
            )
        );
    }

    /// @notice Defensively extract a winner index from the ABI-encoded `completionData`.
    /// @dev For this design-level contract the TEE judge encodes its selected index as a `uint256`
    ///      in `completionData`. The decode is guarded so malformed/short data does not revert here;
    ///      instead `valid` is returned false and the caller rejects the result.
    function _extractWinnerIndex(bytes memory completionData)
        internal
        pure
        returns (bool valid, uint256 index)
    {
        if (completionData.length < 32) {
            return (false, 0);
        }
        index = abi.decode(completionData, (uint256));
        return (true, index);
    }

    /// @notice Minimal uint256 -> decimal string conversion for prompt assembly.
    function _toString(uint256 value) internal pure returns (string memory) {
        if (value == 0) {
            return "0";
        }
        uint256 temp = value;
        uint256 digits;
        while (temp != 0) {
            digits++;
            temp /= 10;
        }
        bytes memory buffer = new bytes(digits);
        while (value != 0) {
            digits -= 1;
            buffer[digits] = bytes1(uint8(48 + uint256(value % 10)));
            value /= 10;
        }
        return string(buffer);
    }
}
