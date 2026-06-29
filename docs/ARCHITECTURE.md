# Architecture Note — Data Boundaries

This note describes **where plaintext Answers exist**, **what is stored on-chain versus off-chain**, and **how Answers reach the AI_Judge** for both tracks of the Privacy-Preserving AI Bounty Judge. It covers the Required Track commit-reveal contract (`src/BountyJudge.sol`) and the Advanced Track TEE-backed design (`src/RitualBountyJudge.sol`).

The single privacy goal across both tracks is the same: a Participant's Answer stays hidden from competitors and on-chain observers until the contest can no longer be gamed by copying. The two tracks reach that goal with different mechanisms, and therefore have different data boundaries.

---

## Required Track — Commit-Reveal (`BountyJudge.sol`)

### Where plaintext Answers exist

| Phase | Plaintext Answer location |
|---|---|
| Submission_Phase | **Off-chain only.** The Participant holds the Answer and Salt locally. On-chain there is only a 32-byte commitment hash. |
| Reveal_Phase | **On-chain, only after a verified reveal.** When `revealAnswer` recomputes `keccak256(abi.encodePacked(answer, salt, msg.sender, bountyId))` and it matches the stored commitment, the plaintext Answer is appended to `eligibleAnswers[bountyId]`. |
| Judging_Phase / Finalization_Phase | **On-chain (public).** Revealed Answers remain in storage as eligible entries and are readable by anyone. |

The key boundary: during Submission_Phase **no plaintext Answer is ever on-chain**. The contract stores only the commitment (`commitments[bountyId][participant]`, a `bytes32`). This is what guarantees hidden-until-deadline and prevents copying — a competitor reading chain state during the submission window sees only opaque hashes.

Plaintext becomes public **by design** during Reveal_Phase. By that point the submission window has closed, so revealing an Answer can no longer help a competitor craft or improve their own committed entry. The commitment binds `msg.sender` and `bountyId` into the preimage, so a copied commitment cannot be revealed by a different address.

### What is stored on-chain vs off-chain

**On-chain (`BountyJudge.sol` storage):**
- `bounties[bountyId]` — owner, `submissionDeadline`, `revealDeadline`, and the `judged` / `winnerRecorded` flags plus `candidateWinnerIndex`, `winnerIndex`, and resolved `winner`.
- `commitments[bountyId][participant]` — the 32-byte commitment hash (the only Answer-related data on-chain during Submission_Phase).
- `eligibleAnswers[bountyId]` — the append-only array of `Entry{ participant, answer }`, populated **only after** a valid reveal. The array index is the canonical identity used by `judgeAll` and `finalizeWinner`.
- `hasRevealed` / `revealedIndex` — reveal bookkeeping.

**Off-chain:**
- The Answer and Salt before reveal (held by the Participant).
- The bounty description / judging criteria. `createBounty` accepts a `metadataURI` that is surfaced via calldata and the `BountyCreated` event but is **not stored on-chain**; the description itself lives off-chain at that URI.
- The judging mechanism. The Required Track performs **no on-chain inference**.

### How Answers reach the AI_Judge

The Required Track is deliberately agnostic about the judging mechanism. The flow is:

1. After `revealDeadline`, the bounty derives into Judging_Phase and the eligible Answers are public on-chain.
2. An **off-chain operator or off-chain AI** reads the eligible Answers (indices `0 .. count-1`) together with the off-chain bounty criteria, evaluates them, and produces a candidate winner index.
3. The Bounty_Owner calls `judgeAll(bountyId, llmInput)` **once** over the entire eligible set. The contract records that the bounty is `judged` and derives an in-range `candidateWinnerIndex` deterministically from `llmInput` (`uint256(keccak256(llmInput)) % count`). The single-operation guarantee is structural: one call covers all answers, never one call per answer.
4. The owner records the final result with `finalizeWinner(bountyId, winnerIndex)`, which resolves the participant at that eligible-answer index as the Winner and makes the bounty permanently report Finalization_Phase.

The AI judging output is **advisory**: a human (the Bounty_Owner) records the final `winnerIndex`. This human-in-the-loop boundary — AI evaluates, human confirms — is intentional and is the subject of the written reflection.

---

## Advanced Track — Ritual-Native Hidden Submissions (`RitualBountyJudge.sol`)

The Advanced Track removes the public reveal step entirely. There is **no Reveal_Phase** (the phases are Submission → Judging → Finalization), and **plaintext Answers never become public on-chain at any point**.

### Where plaintext Answers exist

**Plaintext Answers exist ONLY inside the TEE**, transiently, during decryption and inference at judging time. They never exist on-chain — not during submission, not during judging, and not after finalization.

- A Participant encrypts their Answer with **ECIES to the TEE executor public key** before submitting. Only ciphertext leaves the Participant's machine.
- On-chain, `submitEncrypted` stores the submission only as an opaque `bytes` blob in `encryptedSubmissions[bountyId]`. The contract never decrypts and exposes no plaintext — `encryptedSubmissionAt` returns ciphertext only.
- At judging time the selected TEE executor decrypts the ciphertext **inside the enclave**, where the plaintext lives only for the duration of prompt assembly and inference, then is discarded. Nothing in the response envelope returns the plaintext to the chain.

### What is stored on-chain vs off-chain / inside the TEE

**On-chain (`RitualBountyJudge.sol` storage):**
- `bounties[bountyId]` — owner, `submissionDeadline`, the `decided` flag, and the resolved `winnerIndex` / `winner` (the judging result).
- `encryptedSubmissions[bountyId]` — opaque ECIES **ciphertext blobs only** (Encrypted_Submissions). These are the on-chain references/commitments to each Answer.
- `submitters[bountyId]` — the submitter address parallel to each ciphertext, so a winning index maps back to a participant.
- `hasSubmitted` — one-submission-per-participant bookkeeping.

So on-chain storage holds exactly: **Encrypted_Submissions, the commitments/references (submitter addresses + ciphertext), and judging results** — and nothing else Answer-related.

**Off-chain / inside the TEE:**
- Plaintext Answers (exist only transiently inside the enclave during decryption and inference).
- The decryption keys, held by the TEE executor and never exposed on-chain.
- The assembled batched prompt content (the `LLM_Input`), constructed inside the TEE from the decrypted submissions.
- The bounty description / criteria referenced by the off-chain `metadataURI` (not stored on-chain).

### How Answers reach the AI_Judge

Judging is a **single batched call** to the LLM precompile at `0x0802`, one call per bounty (never one call per Answer):

1. The Bounty_Owner calls `judgeAll(bountyId)` after `submissionDeadline`.
2. The contract selects a **TEE executor from the `TEEServiceRegistry`** (`0x9644e8562cE0Fe12b4deeC4163c064A8862Bf47F`) using **capability `LLM = 1`** with validity checking, taking the first valid node. The deprecated Infernet system is never consulted.
3. It builds **one** precompile request that carries **all** ciphertext submissions in the encrypted-secrets array, pins the model to **`zai-org/GLM-4.7-FP8`**, and invokes `0x0802` exactly once.
4. The TEE executor **decrypts the Encrypted_Submissions inside the enclave**, assembles a **single batched `LLM_Input` prompt** containing every decrypted submission, and runs inference once over the whole set.
5. The precompile returns a result envelope `(bool hasError, bytes completionData, bytes modelMetadata, string errorMessage, (string,string,string) updatedConvoHistory)`. The contract checks **`hasError` first**; `completionData` is parsed only when `hasError == false`. On error, judging is a no-op for winner selection and the freeform `errorMessage` is surfaced — no Winner is recorded. On success, the parsed winner index is validated against the eligible submission count before being recorded, and the submitter at that index becomes the Winner.

This is how the TEE-backed flow removes the public reveal: because plaintext only ever exists inside the TEE during the single batched judging call, there is no need for participants to publicly disclose their Answers to make them eligible, while still preserving the hidden-until-judging guarantee.

---

## Trust assumption: timestamp-derived phases

Both contracts derive the current phase **purely from `block.timestamp`** relative to the stored deadlines and recorded state, rather than from a stored, owner-toggled phase enum. This makes phase enforcement tamper-proof — no actor can advance or rewind a phase; only the chain clock moves it forward.

The trade-off is a documented trust assumption: **`block.timestamp` can be nudged by a few seconds by block producers (miner/validator drift).** Because bounty deadlines operate at contest scale (hours to days), second-level drift around a deadline boundary is immaterial to fairness — it cannot meaningfully open a closed submission window or change which Answers are eligible. The contracts therefore rely on `block.timestamp` for phase derivation without additional oracle or block-number machinery.
