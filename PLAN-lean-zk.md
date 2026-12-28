# Lean-in-zkVM: checking the canonical kernel and compiler

The goal: verify a Lean proof term on-chain by running **Lean's own kernel**
inside a zkVM, not by re-implementing it.

## Shape

Not a port. Lean's trusted computing base is its **kernel**; the elaborator
(compiler) is not trusted and does not need to be proven. So the artifact is:
**the canonical Lean checker accepted this exported declaration**.

- The export is the lean4export NDJSON format (v3.2.0; merged into core as of
  Lean v4.35.0). `leanexport` ships in the toolchain.
- The checker is the canonical one shipped with the toolchain:
  `leanchecker --from-export` (also reachable as `lake check --from-export`).

## Three data classes

| Class | What | Where it lives | Who checks it |
| --- | --- | --- | --- |
| **Pinned** | `statementDigest` (the theorem statement + environment pin), the Lean version, the checker `imageId`, the metric spec | on-chain (`LeanProofRegistry`), small and immutable | contracts recompute ids from it |
| **Generated from code** | `statementId`, `commitmentId`, `availabilityStatement`, payout amounts | nowhere — derived deterministically | anyone; no storage cost |
| **Freeform** | candidate source, the export, packaging, the agent's strategy | the blob (PR-1 `DataRegistry`) + optional archive | the kernel proof + attestation |

## Artifact format

`LeanArtifact` (JSON, canonical bytes → `statementDigest`):

```json
{
  "leanVersion": "4.35.0",
  "checkerProgramId": "<hex>",
  "module": "MyTheorem",
  "statement": "2 + 2 = 4",
  "exportSha256": "<hex of the export file>"
}
```

`statementDigest = sha256(canonicalJSON(statement fields))`.
`commitmentId = PR-1 BlobLib.commitmentId(schemeId, exportSha256)`.
`statementId = keccak256(abi.encode(checkerProgramId, statementDigest))` — the
key `AttestationHub.isAttested` is queried with, and `LeanProofRegistry` pays on.

## Boundary — what is and is not proven

Proven (when the attestation verifies):
- the checker read the export and **the kernel accepted every declaration** in it.

NOT proven by this:
- elaboration (the elaborator runs off-chain, untrusted — as in Lean's own TCB),
- the correctness of the C++ runtime beyond the kernel,
- the zkVM's own soundness (its Lean-verified chips are a separate argument,
  e.g. `sp1-lean`).

## The zkVM host gate (Milestone 0)

**Ziren cannot host this**: Ziren is MIPS32r2 (32-bit), and Lean 4 is 64-bit
only. The guest host must be an rv64 zkVM (SP1 / ZisK / leanVM). No rv64 zkVM
toolchain is installed on this machine, so the guest build is gated; the
checker-export pipeline and the registry contract are landed and tested
independently.

Cross-language note: this repo does not commit a Lean export fixture (the
canonical export of a module is ~6.4M NDJSON lines). The host harness generates
one from a tiny module at test time.
