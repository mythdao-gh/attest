//! Differential check: a real RV64 ELF, built by rustc for
//! `riscv64gc-unknown-none-elf`, runs in the emulator and exits with 42.

use rv64_emu::{Elf, Halt, Machine};

#[test]
fn runs_a_real_rv64_elf() {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/rv64test.elf");
    let bytes = std::fs::read(path).expect("rv64test.elf (built by the fixture script)");
    let elf = Elf::parse(&bytes).expect("parse ELF64");
    let end = elf.image_end() as usize;
    let mut m = Machine::new(end.max(0x20000) + 0x1000, elf.entry);
    elf.load(&mut m).expect("load segments");
    match m.run(1_000_000) {
        Halt::Exit(code) => assert_eq!(code, 42, "the program computes 6*7 and exits with it"),
        other => panic!("expected a clean exit, got {other:?}"),
    }
}
