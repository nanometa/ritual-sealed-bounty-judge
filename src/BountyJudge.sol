// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title BountyJudge - Privacy-preserving commit-reveal bounty contract (Required Track)
/// @notice Participants commit a hash during a submission window, reveal their answer plus a
///         salt after the submission deadline, and the contract verifies the reveal against the
///         commitment. Phase is a pure function of `block.timestamp` and recorded state; there is
///         no stored, owner-toggled phase. This file defines the data layer, events, and custom
///         errors. Function bodies are implemented in subsequent tasks.
contract BountyJudge {
    // ---------------------------------------------------------------------
    // Lifecycle
    // ---------------------------------------------------------------------

    /// @notice Bounty lifecycle phases. The ordinal ordering encodes monotonic advancement
    ///         (Submission -> Reveal -> Judging -> Finalization).
    enum Phase {
        Submission,
        Reveal,
        Judging,
        Finalization
    }

    // ---------------------------------------------------------------------
    // Data models
    // ---------------------------------------------------------------------

    /// @notice Per-bounty state. Phase is derived from the two deadlines plus `winnerRecorded`.
    struct Bounty {
        address owner; // creator; authorized for judgeAll/finalizeWinner
        uint64 submissionDeadline; // unix seconds; submission/reveal phase boundary
        uint64 revealDeadline; // unix seconds; must be > submissionDeadline
        bool exists; // distinguishes created bounties from zero-value slots
        bool judged; // set by judgeAll
        bool winnerRecorded; // set by finalizeWinner; drives terminal Finalization
        uint256 candidateWinnerIndex; // recorded by judgeAll
        uint256 winnerIndex; // recorded by finalizeWinner
        address winner; // resolved participant address
    }

    /// @notice A revealed, eligible answer. Plaintext is only stored AFTER a valid reveal.
    struct Entry {
        address participant; // who revealed
        string answer; // plaintext answer, stored only after a verified reveal
    }

    // ---------------------------------------------------------------------
    // Storage
    // ---------------------------------------------------------------------

    /// @notice Sequential id assigned to the next created bounty.
    uint256 public nextBountyId;

    /// @notice Bounty registry: bountyId => Bounty.
    mapping(uint256 => Bounty) internal bounties;

    /// @notice Per-participant commitment: bountyId => participant => commitment hash.
    mapping(uint256 => mapping(address => bytes32)) internal commitments;

    /// @notice Append-only eligible answers per bounty: bountyId => Entry[]. Index is canonical.
    mapping(uint256 => Entry[]) internal eligibleAnswers;

    /// @notice Reveal bookkeeping: bountyId => participant => has revealed.
    mapping(uint256 => mapping(address => bool)) internal hasRevealed;

    /// @notice Index of a participant's entry in eligibleAnswers: bountyId => participant => index.
    mapping(uint256 => mapping(address => uint256)) internal revealedIndex;

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------

    event BountyCreated(
        uint256 indexed bountyId,
        address indexed owner,
        uint64 submissionDeadline,
        uint64 revealDeadline
    );
    event CommitmentSubmitted(uint256 indexed bountyId, address indexed participant);
    event AnswerRevealed(uint256 indexed bountyId, address indexed participant, uint256 index);
    event Judged(uint256 indexed bountyId, uint256 candidateWinnerIndex);
    event WinnerFinalized(uint256 indexed bountyId, uint256 indexed winnerIndex, address indexed winner);

    // ---------------------------------------------------------------------
    // Custom errors
    // ---------------------------------------------------------------------

    error BountyDoesNotExist();
    error SubmissionNotAfterCreation();
    error RevealNotAfterSubmission();
    error NotOwner();
    error NotSubmissionPhase();
    error NotRevealPhase();
    error NotJudgingPhase();
    error InvalidCommitment();
    error CommitmentAlreadyExists();
    error NoCommitment();
    error AlreadyRevealed();
    error CommitmentMismatch();
    error InvalidAnswerLength();
    error NoEligibleAnswers();
    error AlreadyJudged();
    error JudgingNotComplete();
    error AlreadyFinalized();
    error WinnerIndexOutOfRange();

    // ---------------------------------------------------------------------
    // Modifiers (existence & access control)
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
    // Modifiers (phase guards)
    // ---------------------------------------------------------------------

    /// @notice Reverts if bounty `id` is not currently in Submission_Phase.
    modifier onlySubmissionPhase(uint256 id) {
        if (_phase(id) != Phase.Submission) revert NotSubmissionPhase();
        _;
    }

    /// @notice Reverts if bounty `id` is not currently in Reveal_Phase.
    modifier onlyRevealPhase(uint256 id) {
        if (_phase(id) != Phase.Reveal) revert NotRevealPhase();
        _;
    }

    /// @notice Reverts if bounty `id` is not currently in Judging_Phase.
    modifier onlyJudgingPhase(uint256 id) {
        if (_phase(id) != Phase.Judging) revert NotJudgingPhase();
        _;
    }

    // ---------------------------------------------------------------------
    // Phase derivation
    // ---------------------------------------------------------------------

    /// @notice Derive the current phase of a bounty as a pure function of recorded state and
    ///         the block timestamp. Finalization is terminal and checked first: once a winner is
    ///         recorded the bounty reports Finalization for all subsequent reads regardless of
    ///         `block.timestamp`.
    /// @dev Assumes the bounty exists; callers guard with `bountyExists`.
    function _phase(uint256 id) internal view returns (Phase) {
        Bounty storage b = bounties[id];
        if (b.winnerRecorded) return Phase.Finalization;
        if (block.timestamp <= b.submissionDeadline) return Phase.Submission;
        if (block.timestamp <= b.revealDeadline) return Phase.Reveal;
        return Phase.Judging;
    }

    // ---------------------------------------------------------------------
    // Creation
    // ---------------------------------------------------------------------

    /// @notice Create a new bounty with a submission window and a reveal window.
    /// @dev Validates deadline ordering before any state write, so a revert stores nothing.
    /// @param submissionDeadline Unix seconds; must be strictly after the creation timestamp.
    /// @param revealDeadline Unix seconds; must be strictly after `submissionDeadline`.
    /// @param metadataURI Off-chain pointer to the bounty description/criteria (not stored on-chain).
    /// @return bountyId The sequential id assigned to the created bounty.
    function createBounty(
        uint256 submissionDeadline,
        uint256 revealDeadline,
        string calldata metadataURI
    ) external returns (uint256 bountyId) {
        // Validate deadline ordering BEFORE any write (Req 1.7).
        if (submissionDeadline <= block.timestamp) revert SubmissionNotAfterCreation();
        if (revealDeadline <= submissionDeadline) revert RevealNotAfterSubmission();

        // metadataURI is an off-chain reference; it is surfaced via calldata/logs but not stored.
        metadataURI;

        bountyId = nextBountyId++;

        Bounty storage b = bounties[bountyId];
        b.owner = msg.sender;
        b.submissionDeadline = uint64(submissionDeadline);
        b.revealDeadline = uint64(revealDeadline);
        b.exists = true;
        b.judged = false;
        b.winnerRecorded = false;

        emit BountyCreated(bountyId, msg.sender, uint64(submissionDeadline), uint64(revealDeadline));
    }

    // ---------------------------------------------------------------------
    // Participant actions
    // ---------------------------------------------------------------------

    /// @notice Submit a 32-byte commitment for an existing bounty during Submission_Phase.
    /// @dev Stores only the commitment hash; no plaintext answer is recorded (Req 2.7, 4.1).
    ///      All guard checks run before any state write, so a revert leaves storage unchanged.
    /// @param bountyId The bounty to commit to.
    /// @param commitment The non-zero commitment hash
    ///        `keccak256(abi.encodePacked(answer, salt, msg.sender, bountyId))`.
    function submitCommitment(uint256 bountyId, bytes32 commitment)
        external
        bountyExists(bountyId)
        onlySubmissionPhase(bountyId)
    {
        // Reject the zero commitment (Req 2.4).
        if (commitment == bytes32(0)) revert InvalidCommitment();
        // Reject a duplicate commitment, preserving the original (Req 2.5, 4.6).
        if (commitments[bountyId][msg.sender] != bytes32(0)) revert CommitmentAlreadyExists();

        // Store only the 32-byte commitment (Req 2.1, 2.7).
        commitments[bountyId][msg.sender] = commitment;

        emit CommitmentSubmitted(bountyId, msg.sender);
    }

    /// @notice Reveal a previously committed answer during Reveal_Phase.
    /// @dev All guard checks (existence, phase, commitment presence, prior reveal, answer length,
    ///      and hash match) run before any state write, so a revert leaves storage unchanged
    ///      (Req 3.4, 4.4, 8.4). Plaintext is stored only after the commitment is verified.
    /// @param bountyId The bounty to reveal against.
    /// @param answer The plaintext answer whose UTF-8 byte length must be in [1, 4096] (Req 3.8).
    /// @param salt The salt used when constructing the original commitment.
    function revealAnswer(uint256 bountyId, string calldata answer, bytes32 salt)
        external
        bountyExists(bountyId)
        onlyRevealPhase(bountyId)
    {
        // Caller must have a stored commitment (Req 3.6).
        bytes32 commitment = commitments[bountyId][msg.sender];
        if (commitment == bytes32(0)) revert NoCommitment();
        // A participant may become eligible at most once (Req 3.7).
        if (hasRevealed[bountyId][msg.sender]) revert AlreadyRevealed();
        // Bound the answer size (Req 3.8).
        uint256 len = bytes(answer).length;
        if (len < 1 || len > 4096) revert InvalidAnswerLength();

        // Verify the reveal against the stored commitment (Req 3.4, 4.4).
        bytes32 computed = keccak256(abi.encodePacked(answer, salt, msg.sender, bountyId));
        if (computed != commitment) revert CommitmentMismatch();

        // Match: append the eligible answer and record bookkeeping (Req 3.2, 3.3, 4.3).
        uint256 index = eligibleAnswers[bountyId].length;
        eligibleAnswers[bountyId].push(Entry({participant: msg.sender, answer: answer}));
        revealedIndex[bountyId][msg.sender] = index;
        hasRevealed[bountyId][msg.sender] = true;

        emit AnswerRevealed(bountyId, msg.sender, index);
    }

    // ---------------------------------------------------------------------
    // Owner actions
    // ---------------------------------------------------------------------

    /// @notice Judge all eligible answers for a bounty in a single owner-only operation.
    /// @dev All guard checks (existence, ownership, phase, eligibility, prior judging) run before
    ///      any state write, so a revert leaves storage unchanged (Req 5.4, 5.5, 5.6, 5.7, 8.2).
    ///      The Required Track performs no on-chain inference: the `llmInput` payload represents the
    ///      off-chain judging request, and a deterministic in-range candidate index is recorded for
    ///      the owner to confirm via `finalizeWinner`. The single-operation guarantee (Req 5.2) is
    ///      structural: one call covers the entire eligible set, indices `0 .. count-1` (Req 5.1, 5.3).
    /// @param bountyId The bounty to judge.
    /// @param llmInput Off-chain judging request payload; consumed to derive a deterministic candidate.
    function judgeAll(uint256 bountyId, bytes calldata llmInput)
        external
        bountyExists(bountyId)
        onlyOwner(bountyId)
        onlyJudgingPhase(bountyId)
    {
        // Require at least one eligible answer to judge over (Req 5.5).
        uint256 count = eligibleAnswers[bountyId].length;
        if (count < 1) revert NoEligibleAnswers();

        Bounty storage b = bounties[bountyId];
        // Judging happens at most once (Req 5.7).
        if (b.judged) revert AlreadyJudged();

        // Required Track: no on-chain inference. Derive a deterministic candidate over the full
        // eligible set (indices 0 .. count-1). Using llmInput keeps the choice reproducible and
        // always in range (Req 5.1, 5.2, 5.3).
        uint256 candidateWinnerIndex = uint256(keccak256(llmInput)) % count;

        b.candidateWinnerIndex = candidateWinnerIndex;
        b.judged = true;

        emit Judged(bountyId, candidateWinnerIndex);
    }

    /// @notice Confirm and permanently record the winner of a bounty (owner-only, terminal).
    /// @dev All guard checks (existence, ownership, judging-complete, prior finalization, and
    ///      index range) run before any state write, so a revert leaves storage unchanged
    ///      (Req 6.4, 6.5, 6.6, 7.2, 7.3, 8.x). `finalizeWinner` runs during Judging_Phase: the
    ///      `judged` flag gates this call but does not by itself change the derived phase, so a
    ///      judged-but-not-finalized bounty is still in Judging_Phase (Req 6.1, 1.5). Recording a
    ///      winner sets `winnerRecorded = true`, which makes `_phase` report Finalization
    ///      permanently for all subsequent reads (Req 1.5, 1.8).
    /// @param bountyId The bounty to finalize.
    /// @param winnerIndex Index into `eligibleAnswers[bountyId]`; must be in `[0, count-1]`.
    function finalizeWinner(uint256 bountyId, uint256 winnerIndex)
        external
        bountyExists(bountyId)
        onlyOwner(bountyId)
    {
        Bounty storage b = bounties[bountyId];
        // Judging must have completed before a winner can be confirmed (Req 6.4).
        if (!b.judged) revert JudgingNotComplete();
        // A winner is recorded at most once; once finalized the bounty is terminal (Req 6.5).
        if (b.winnerRecorded) revert AlreadyFinalized();
        // The chosen index must reference an existing eligible answer (Req 6.3).
        if (winnerIndex >= eligibleAnswers[bountyId].length) revert WinnerIndexOutOfRange();

        // Resolve the winner from the canonical eligible-answer index (Req 6.1, 6.2).
        address winner = eligibleAnswers[bountyId][winnerIndex].participant;
        b.winner = winner;
        b.winnerIndex = winnerIndex;
        b.winnerRecorded = true;

        emit WinnerFinalized(bountyId, winnerIndex, winner);
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------
    /// @notice Number of eligible (revealed) answers recorded for a bounty.
    function eligibleAnswerCount(uint256 bountyId)
        external
        view
        bountyExists(bountyId)
        returns (uint256)
    {
        return eligibleAnswers[bountyId].length;
    }

    /// @notice Return the participant and plaintext answer stored at `index` for a bounty.
    function eligibleAnswerAt(uint256 bountyId, uint256 index)
        external
        view
        bountyExists(bountyId)
        returns (address participant, string memory answer)
    {
        Entry storage e = eligibleAnswers[bountyId][index];
        return (e.participant, e.answer);
    }

    /// @notice Return the current derived phase of a bounty.
    function getPhase(uint256 bountyId) external view bountyExists(bountyId) returns (Phase) {
        return _phase(bountyId);
    }

    /// @notice Return the stored commitment for a participant on a bounty.
    /// @dev Returns bytes32(0) when the participant has no stored commitment.
    function getCommitment(uint256 bountyId, address participant)
        external
        view
        bountyExists(bountyId)
        returns (bytes32)
    {
        return commitments[bountyId][participant];
    }

    /// @notice Return the recorded winner state for a bounty.
    /// @dev `recorded` is false until `finalizeWinner` runs; `winnerIndex` and `winner` are the
    ///      zero values until a winner is recorded (Req 6.1, 6.2).
    function getWinner(uint256 bountyId)
        external
        view
        bountyExists(bountyId)
        returns (bool recorded, uint256 winnerIndex, address winner)
    {
        Bounty storage b = bounties[bountyId];
        return (b.winnerRecorded, b.winnerIndex, b.winner);
    }
}
