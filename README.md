# 🔐 Ritual Sealed Bounty Judge

> **Privacy-preserving AI bounty judging.** Participants' answers stay *sealed* until judging time — then an LLM helps select the winner. Hiding submissions until judging prevents copying and last-minute plagiarism, so the contest measures original work rather than the ability to clone a leading answer.

![Solidity](https://img.shields.io/badge/Solidity-0.8.24-363636?logo=solidity)
![Built with Foundry](https://img.shields.io/badge/built%20with-Foundry-FFA500)
![Tests](https://img.shields.io/badge/tests-43%20passing-brightgreen)
![Ritual Chain](https://img.shields.io/badge/Ritual-chain%201979-7E5BEF)
![License](https://img.shields.io/badge/license-MIT-blue)

> 🍴 Forked from [`cozfuttu/ritual-chain-workshop`](https://github.com/cozfuttu/ritual-chain-workshop) — reworked into a Foundry project with two tracks, property/fuzz tests, and a live on-chain deployment.

---

## 🚀 Live on Ritual Chain (testnet · chain 1979)

The Required Track contract is **deployed and verified live**, and the full lifecycle has been exercised **end-to-end on-chain**.

| | |
|---|---|
| **`BountyJudge` contract** | [`0x3fFE50AEFC0F20b533B61192023208EE7d98C8C2`](https://explorer.ritualfoundation.org/address/0x3fFE50AEFC0F20b533B61192023208EE7d98C8C2) |
| **Deploy transaction** | [`0x5dd04da5…b514d587`](https://explorer.ritualfoundation.org/tx/0x5dd04da540c20375ea2eb72a0d3088ab24088e293203a9b1f9b10514b514d587) |
| RPC | `https://rpc.ritualfoundation.org` |
| Explorer | `https://explorer.ritualfoundation.org` |

**Full lifecycle demo (bounty `#1`) — every phase landed on-chain:**

| Step | Function | Transaction |
|---|---|---|
| 1 | `createBounty` | [`0x7ea51759…41ec0`](https://explorer.ritualfoundation.org/tx/0x7ea51759b589c71406c41a217a8b7eb6e902fe1416c562205254cf65bae41ec0) |
| 2 | `submitCommitment` | [`0x423cea7f…b72c4`](https://explorer.ritualfoundation.org/tx/0x423cea7f0cfff27b5c59e2686c4ca9704d76b6d6777228b46699d878106b72c4) |
| 3 | `revealAnswer` | [`0x15c52aaf…2870b6`](https://explorer.ritualfoundation.org/tx/0x15c52aaff67636e75be48738381f8b4ca89782598acc3db7f34ea532982870b6) |
| 4 | `judgeAll` | [`0xdf43340c…3968a4`](https://explorer.ritualfoundation.org/tx/0xdf43340cd587b066ae3aba4a38920a2e2f528c5e8f777b0c981fc275c53968a4) |
| 5 | `finalizeWinner` | [`0x15f44b88…46a93b`](https://explorer.ritualfoundation.org/tx/0x15f44b8872de0fc2003f4dcb8df8f62e59fd9333611262c55d17dd3c4746a93b) |

Final on-chain state: a sealed answer was committed, revealed and verified, judged, and a winner recorded — `getPhase` reports `Finalization` (terminal).

---

## ⚡ Quick start

```bash
# 1. Install the test dependency (forge-std)
forge install foundry-rs/forge-std

# 2. Build and test
forge build
forge test            # 43 tests (unit + property/fuzz), fuzz.runs = 256

# 3. Deploy (set PRIVATE_KEY + RITUAL_RPC_URL in .env first — see .env is gitignored)
forge script script/Deploy.s.sol:DeployScript --rpc-url ritual --broadcast
```

> ⚠️ **Never commit secrets.** `.env` (which holds the deployer `PRIVATE_KEY`) is gitignored. Use a throwaway, testnet-only key.

---

## Two tracks

- **Required Track — Commit-Reveal Bounty (`src/BountyJudge.sol`):** a standalone contract
  deployable on any EVM chain. Hidden-until-deadline is achieved purely with cryptographic
  commitments (`keccak256`) and on-chain phase enforcement derived from `block.timestamp`.
  No external services or precompiles are required.
- **Advanced Track — Ritual-Native Hidden Submissions (`src/RitualBountyJudge.sol`):** a
  TEE-backed variant for Ritual Chain that replaces the public reveal with encrypted
  submissions and a single batched call to the LLM precompile at `0x0802`. Plaintext
  answers only ever exist inside the TEE.

## Bounty Lifecycle

A bounty moves through four phases. In the Required Track the phase is **not** a stored,
owner-toggled value — it is a pure function of `block.timestamp`, the two stored deadlines,
and whether a winner has been recorded. No actor can advance or rewind a phase; only the
chain clock does.

```
                createBounty
                     │
                     ▼
        ┌────────────────────────┐
        │   Submission_Phase     │  submitCommitment
        │  now <= submissionDL   │
        └────────────────────────┘
                     │  now > submissionDeadline
                     ▼
        ┌────────────────────────┐
        │     Reveal_Phase       │  revealAnswer
        │  now <= revealDL       │
        └────────────────────────┘
                     │  now > revealDeadline
                     ▼
        ┌────────────────────────┐
        │     Judging_Phase      │  judgeAll → finalizeWinner (owner only)
        │  now > revealDL        │
        └────────────────────────┘
                     │  finalizeWinner records the winner
                     ▼
        ┌────────────────────────┐
        │  Finalization_Phase    │  terminal; winner immutable
        │  winnerRecorded == true│
        └────────────────────────┘
```

Phase is derived by the contract's internal `_phase(bountyId)` helper:

```
if winnerRecorded                 -> Finalization   (terminal, regardless of timestamp)
else if now <= submissionDeadline -> Submission
else if now <= revealDeadline     -> Reveal
else                              -> Judging
```

Finalization is checked first and is terminal: once a winner is recorded the bounty reports
`Finalization` for all subsequent reads regardless of `block.timestamp`. The `judged` flag
gates `finalizeWinner` but does not by itself change the derived phase, which is why
`finalizeWinner` can run while the bounty is still time-wise in Judging_Phase.

### How each function maps to a phase

| Function | Phase | Caller | What it does |
|---|---|---|---|
| `createBounty(submissionDeadline, revealDeadline, metadataURI)` | — (enters Submission) | anyone | Validates `submissionDeadline > now` and `revealDeadline > submissionDeadline`, assigns a sequential `bountyId`, records `msg.sender` as owner. |
| `submitCommitment(bountyId, commitment)` | Submission_Phase | any participant | Stores a single non-zero 32-byte commitment per participant. No plaintext is stored. |
| `revealAnswer(bountyId, answer, salt)` | Reveal_Phase | committed participant | Recomputes `keccak256(abi.encodePacked(answer, salt, msg.sender, bountyId))` and, on match, appends the plaintext answer to the eligible-answer array. |
| `judgeAll(bountyId, llmInput)` | Judging_Phase | owner only | Evaluates the entire eligible set in one operation, marks the bounty `judged`, and records a candidate winner index. |
| `finalizeWinner(bountyId, winnerIndex)` | Judging_Phase → Finalization | owner only | Records the participant at `winnerIndex` as the Winner and makes the bounty terminal. |

**The commitment scheme.** A commitment is
`keccak256(abi.encodePacked(answer, salt, msg.sender, bountyId))`. Binding `msg.sender` and
`bountyId` into the preimage means a commitment copied from another participant cannot be
revealed by a different address — the recomputed hash uses the copier's address and will
never match. This is the anti-copying guarantee. The `salt` (a 32-byte secret) prevents
brute-forcing the answer from the commitment alone.

**Answer constraints.** A revealed answer must have a UTF-8 byte length in `[1, 4096]`. This
caps storage griefing and keeps gas predictable.

## Build and Test (Foundry)

The project is built and tested with [Foundry](https://book.getfoundry.sh/) (`forge` /
`cast`). Foundry's native fuzzer maps directly onto the property-based testing this design
calls for, and `vm.warp()` makes time-based phase testing straightforward.

Standard commands:

```bash
forge build         # compile src/ and test/
forge test          # run the full suite (unit + property/fuzz tests)
forge test -vvv     # verbose output with traces on failure
forge fmt           # format Solidity sources
```

Fuzz / property tests run at **`fuzz.runs = 256`** iterations (configured in `foundry.toml`;
the design requires a minimum of 100). Stateful invariant tests use `runs = 256`,
`depth = 64`. The compiler is pinned to `solc 0.8.24` with `evm_version = "cancun"` and
`via_ir = true` (the Advanced Track encodes the full 30-field `0x0802` request in one
`abi.encode` call, which needs the IR pipeline).

> **Note on this environment:** `forge` is installed under WSL here, not on the Windows
> PATH. From WSL the standard commands above work as written. A convenience wrapper can be
> invoked from Windows (for example `wsl forge build` / `wsl forge test`), but the canonical
> usage is plain `forge build` and `forge test` in any environment where Foundry is on the
> PATH.

## Reveal-Case Test Plan

The required reveal-case matrix (Requirement 9.3) covers the matching reveal plus the error
and boundary modes around it. Each case is an explicit example/edge-case unit test in
`test/RevealCases_Unit.t.sol`, complementing the property/fuzz tests (one file per property,
`test/*_Prop*.t.sol`).

| # | Case | Setup | Expected |
|---|---|---|---|
| 1 | **Matching reveal** | Commit `H(answer, salt, sender, id)`; warp to Reveal; reveal the same triple | Succeeds; eligible answer recorded at its index; `AnswerRevealed` emitted |
| 2 | **Non-matching reveal** | Commit a hash; reveal with an altered answer (or altered salt) | Reverts `CommitmentMismatch`; eligible count unchanged |
| 3 | **Wrong-phase reveal (too early)** | Commit; reveal while still in Submission_Phase | Reverts `NotRevealPhase` |
| 4 | **Wrong-phase reveal (too late)** | Commit; warp past `revealDeadline`; reveal | Reverts `NotRevealPhase` |
| 5 | **Reveal with no commitment** | A fresh address (no stored commitment) calls `revealAnswer` | Reverts `NoCommitment` |
| 6 | **Duplicate commitment** | Submit `c1`; submit `c2` from the same address | Reverts `CommitmentAlreadyExists`; stored commitment remains `c1` |
| 7 | **Owner-only enforcement** | A non-owner calls `judgeAll` / `finalizeWinner` | Reverts `NotOwner`; no state change |
| 8 | **winnerIndex out of range** | Judge with `n` entries; finalize with index `n` | Reverts `WinnerIndexOutOfRange`; no winner recorded |
| 9 | **Double finalization** | Finalize once; finalize again | Reverts `AlreadyFinalized`; existing winner preserved |
| 10 | **Zero / empty boundaries** | Zero commitment; empty answer; 4097-byte answer | Reverts `InvalidCommitment` / `InvalidAnswerLength` |
| 11 | **No eligible answers** | Reach Judging_Phase with zero reveals; call `judgeAll` | Reverts `NoEligibleAnswers` |
| 12 | **Finalize before judging** | Reach Judging_Phase; call `finalizeWinner` without `judgeAll` | Reverts `JudgingNotComplete` |

Every function validates all inputs before mutating state, so a revert leaves storage in its
prior state (the "leave all stored state unchanged" guarantees the cases above assert).

## Advanced Track: TEE-Backed Hidden Submissions

The Advanced Track (`src/RitualBountyJudge.sol`) reaches the same hidden-until-judging
guarantee **without a public reveal step**. Instead of committing a hash and later disclosing
the plaintext on-chain, participants submit their answer once, as an opaque ECIES ciphertext
encrypted to the TEE executor's public key:

```solidity
function submitEncrypted(uint256 bountyId, bytes calldata encryptedSubmission) external;
function judgeAll(uint256 bountyId) external; // owner only; one batched 0x0802 call
function getJudgingResult(uint256 bountyId) external view returns (bool decided, uint256 winnerIndex);
```

Because the answer is never revealed on-chain, the lifecycle collapses to three phases —
`Submission`, `Judging`, `Finalization` — with no `Reveal` phase.

**How the reveal step is removed while preserving privacy:**

- **Encrypted submissions only.** The contract stores ciphertext blobs (`bytes`) and never
  decrypts them. No function returns plaintext, before or after judging. Plaintext only ever
  exists inside the TEE during decryption and inference.
- **Single batched judging call.** At judging time the owner makes exactly one call to the
  LLM precompile at `0x0802` per bounty, carrying all ciphertext submissions in one batched
  request — never one call per answer. The TEE executor decrypts every submission inside the
  enclave, assembles a single batched prompt, and runs inference.
- **Pinned model.** Judging is pinned to the model `zai-org/GLM-4.7-FP8`.
- **Executor selection.** The TEE executor is selected from the `TEEServiceRegistry`
  (`0x9644e8562cE0Fe12b4deeC4163c064A8862Bf47F`) by querying for capability `LLM = 1`. The
  deprecated Infernet system is never used for any inference step.
- **Error-safe result handling.** The `0x0802` response envelope is decoded with its
  `hasError` field checked first; `completionData` is only parsed when `hasError == false`,
  and the parsed winner index is validated against the eligible count before it is recorded.
  An errored envelope is a no-op for winner selection.

The net effect: the commit-reveal track keeps answers hidden using cryptography plus phase
timing and reveals plaintext on-chain during Reveal_Phase, while the TEE track keeps answers
encrypted on-chain for their entire life and only ever exposes plaintext inside the enclave
at judging time. Both guarantee that no competitor can read a submission before judging.

## Repository Layout

| Path | Purpose |
|---|---|
| `src/BountyJudge.sol` | Required Track commit-reveal contract |
| `src/RitualBountyJudge.sol` | Advanced Track TEE-backed contract (design-level) |
| `test/RevealCases_Unit.t.sol` | Explicit reveal-case unit/edge tests (the 12-case matrix) |
| `test/*_Prop*.t.sol` | Property/fuzz tests, one file per property (Properties 1-19 Required Track, Property 20 Advanced Track) |
| `foundry.toml` | Foundry configuration (`solc 0.8.24`, `fuzz.runs = 256`, `via_ir`) |
| `docs/ARCHITECTURE.md` | Data-boundary note (on-chain vs. off-chain vs. TEE) |
| `docs/REFLECTION.md` | Written reflection on public/hidden/AI-vs-human decisions |

## Trust and Safety Notes

- **Timestamp trust.** Phases derive from `block.timestamp`, which validators can nudge by a
  few seconds. Deadlines are contest-scale (hours/days), so second-level drift is immaterial.
- **No value transfer.** The Required Track holds no funds and makes no external calls, so
  there is no reentrancy surface. Check-Effects-Interactions is still followed so prize
  escrow can be added safely later.
- **Owner trust.** The Bounty_Owner is trusted to call `judgeAll`/`finalizeWinner` honestly;
  the AI judging output is advisory and the owner records the final `winnerIndex`. This
  human-in-the-loop boundary is the subject of `docs/REFLECTION.md`.
