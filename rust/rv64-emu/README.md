# rv64-emu — a 32-bit guest that hosts 64-bit code

The Lean kernel is a 64-bit program; the Ziren zkVM is 32-bit (MIPS32r2). A
Ziren guest cannot host the checker directly — but it can **emulate** a 64-bit
machine. This crate is that emulator: a deterministic, `no_std` RV64IM
interpreter, small enough to run inside the zkVM guest.

## What it is

- RV64IM: base integer ISA + M extension (mul/div), the instructions a
  statically-linked guest needs.
- No floating point, no compressed (RVC) instructions, no general CSRs.
- Fails closed: an unimplemented encoding or an out-of-bounds access is a
  `Trap`, not a silent misstep.
- `ecall` with `a7 = 93` halts with `a0` as the exit code.

## What is proven, and by what

The Ziren guest (`attest/rust/attest-rv64-guest`) reads an RV64IM ELF, runs it in
this emulator for a bounded instruction budget, and commits
`(ok, exit_code)`. The zkVM proof therefore attests *"this ELF, run for at most
`fuel` instructions, exited with `code`"* — the emulator is part of the guest,
so it is inside the proof, not trusted outside it.

## Tests

```sh
cargo test --release        # 5 unit tests + a real rv64 ELF (built by rustc)
```

The ELF test builds a program for `riscv64gc-unknown-none-elf`
(`RUSTFLAGS="-C target-feature=-c"`, `.option norvc`) that exits with 42, loads
it, and asserts the emulator reports `Exit(42)`.

## Measured

Running that 1400-byte ELF in the Ziren guest: **66,101 instructions**, exit 42.
A non-ELF input is rejected (ok=0).

## Measured: the real `leanchecker`

Two instruction counts, both native (valgrind lackey, Linux aarch64) on the
canonical toolchain, `theorem two_plus_two : 2 + 2 = 4 := rfl`:

| Checker invocation | rv64 instructions | what it is |
| --- | --- | --- |
| `leanchecker Test` (replays the `.olean`) | **565,191,298** | the module path |
| `leanchecker --from-export Test.ndjson` | **28,663,460,674** | the export path (345 MB NDJSON) |

Baselines show the shape:

- `def x : Nat := 1` (nothing to prove): 564,832,315 — i.e. **the Lean prelude
  replay is ~564M of the 565M**; the theorem adds ~0.36M.
- `theorem t : True := trivial`: 417,568,285 (less than `2+2` because `Nat`
  literals pull in more of the prelude than `True`).
- Three `True := trivial` theorems: 564,912,523 — ~1% more than one, so the
  per-declaration cost is small; the fixed prelude replay dominates.

**The emulator costs 119.3×**: 30,000,005 rv64 instructions of a tight loop ran
as 3,580,066,626 Ziren instructions (measured in the Ziren guest).

**Ziren proves at ~12.56M instructions/s** on this machine: 3.58B instructions
took 4m45s (285 s) including proof generation and native verification.

So the two paths, extrapolated (rv64 count × 119.3 ÷ 12.56M instr/s):

| Path | Ziren instructions | Wall clock |
| --- | --- | --- |
| `leanchecker Test` (module) | ~67.4 billion | **~1.5 hours** |
| `leanchecker --from-export` | ~3.42 trillion | **~76 hours** |

The export path is ~50× the module path: parsing 345 MB of NDJSON dominates.
The module path is the one to build on — it is the same kernel replay, and the
prelude replay is the 564M fixed cost that a persistent/prelude-pinned design
would cut out.
