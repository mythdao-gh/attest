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

## Lean version pin — 4.35.0 (do not bump)

The checker version is pinned at **Lean 4.35.0** and a toolchain bump is
explicitly declined for this path (decided 2026-12-28 with the coordinated
lean-models rollout, which otherwise moves to v4.38.x). Four things make the
version load-bearing:

1. `leanexport` (lean4export NDJSON v3.2.0) landed **in core at 4.35.0** — the
   pipeline needs it in the toolchain.
2. `checkerProgramId` is the zkVM image id of the built `leanchecker` binary; a
   new Lean version is a new binary, so every
   `statementId = keccak256(abi.encode(checkerProgramId, statementDigest))`
   changes domain and existing attestations stop matching.
3. `statementDigest` covers `leanVersion` (see Artifact format), so artifacts
   never collide across versions — but clients must rebuild at the new one.
4. The measured numbers are 4.35.0-specific and would need re-measuring:
   `leanchecker Test` = 565,191,298 rv64 instrs, `--from-export` =
   28,663,460,674 (~564M of it the fixed prelude replay) — see
   `rust/rv64-emu/README.md`.

Related: `.olean` files are version- **and** architecture-locked (an .olean from
a different-arch Lean build is rejected: `Could not find any oleans for`), so
any fixture must be built with the target toolchain.

If `lean-models` content is ever proved through this path, build it with 4.35.0
too (a matching version) — an export cannot be replayed by a different checker.

## The zkVM host — in-VM rv64 emulation (resolved)

**Ziren is MIPS32r2 (32-bit) and Lean 4 is 64-bit only**, so the canonical
checker cannot run natively in the Ziren guest. That was the Milestone 0 gate;
it is **closed by emulating rv64 inside the 32-bit guest** rather than waiting
for an rv64 zkVM (SP1 / ZisK / leanVM) toolchain:

- `rust/rv64-emu/` — a no_std, dependency-free RV64IM emulator (base + M; no
  RVC, no FP, deterministic CSRs; a fail-closed ELF64 loader; a fuel bound
  exposing `Halt::{Exit, Trap, OutOfFuel}`).
- `rust/attest-rv64-guest/` — a Ziren guest that reads a fuel + an ELF, runs it,
  and commits `ok:u8, code:u64` (ok=1 only on `Halt::Exit`), i.e. the proof
  attests "this ELF, run for at most fuel instructions, exited with this code".
- `rust/attest-rv64-host/` — takes an ELF, runs it via `ProverClient`
  (proof only with `ZIREN_PROVE=1`; `FUEL` env for the bound).

Measured cost: the emulator costs **119.3×** Ziren instructions per emulated
rv64 instruction (a 30M-instruction loop ran as 3.58B Ziren instructions), and
Ziren proves at ~12.56M instr/s here → the module path (`leanchecker` on a
`.olean`, 565,191,298 rv64 instrs) is **~67.4B Ziren instrs ≈ 1.5 h** of
proving; the export path is ~3.42T ≈ 76 h and is intractable. So the in-VM
checker **must read `.olean` directly** (`leanchecker Test`), not
`--from-export`. See `rust/rv64-emu/README.md`.

Cross-language note: this repo does not commit a Lean export fixture (the
canonical export of a module is ~6.4M NDJSON lines). The host harness generates
one from a tiny module at test time.
