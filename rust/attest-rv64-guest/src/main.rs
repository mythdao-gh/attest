//! Ziren guest: run an RV64IM ELF inside the (32-bit) zkVM by emulation.
//!
//! Input:  u64 fuel, then the ELF bytes (length-prefixed).
//! Output: committed `ok: u8`, `code: u64` (the exit code when `ok == 1`).
//!
//! This is the host-side dependency of PR-3: the Lean kernel is a 64-bit
//! program, Ziren is 32-bit, so the guest emulates a 64-bit machine. The proof
//! attests "this ELF, run for at most `fuel` instructions, exited with `code`".

#![no_std]
#![no_main]

extern crate alloc;
use alloc::vec::Vec;
use rv64_emu::{Elf, Halt, Machine};
use zkm_zkvm::io::{commit, read};

zkm_zkvm::entrypoint!(main);

pub fn main() {
    let fuel = read::<u64>();
    let elf_bytes = read::<Vec<u8>>();

    let elf = match Elf::parse(&elf_bytes) {
        Some(e) => e,
        None => {
            commit(&0u8);
            commit(&0u64);
            return;
        }
    };
    let end = elf.image_end() as usize;
    let mut m = Machine::new(end.max(0x2_0000) + 0x1000, elf.entry);
    if elf.load(&mut m).is_err() {
        commit(&0u8);
        commit(&0u64);
        return;
    }
    match m.run(fuel) {
        Halt::Exit(code) => {
            commit(&1u8);
            commit(&code);
        }
        _ => {
            commit(&0u8);
            commit(&0u64);
        }
    }
}
