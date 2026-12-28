//! A minimal RV64IM interpreter, `no_std` and deterministic.
//!
//! The Lean kernel is a 64-bit program and the Ziren zkVM is 32-bit (MIPS32r2),
//! so a Ziren guest cannot host the checker directly. It can, however, *emulate*
//! a 64-bit machine: this crate is that emulator. The guest runs an RV64IM ELF
//! inside it and commits the resulting public values, so the zkVM proves the run.
//!
//! Scope: the base integer ISA + M extension (mul/div), which is what a
//! statically-linked guest needs. No floating point, no compressed (RVC)
//! instructions, no CSRs beyond the handful the ABI touches (cycle counters are
//! fixed at 0 for determinism).
//!
//! Memory is a flat little-endian byte array; the ELF loader places PT_LOAD
//! segments at their physical addresses and the entry point is where execution
//! begins. ECALL/EBREAK stop the machine and report a halt reason.

#![no_std]
extern crate alloc;

use alloc::vec::Vec;

/// Halt reason: the machine stopped for a reason the caller can report.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Halt {
    /// `ecall` with a7 = 93 (exit) — `a0` is the exit code.
    Exit(u64),
    /// `ebreak`, or an instruction the emulator does not implement.
    Trap,
    /// Ran out of the instruction budget.
    OutOfFuel,
}

/// A tiny RV64IM machine: 32 general-purpose registers (x0 hardwired to zero),
/// a program counter, and a flat byte-addressed memory.
pub struct Machine {
    regs: [u64; 32],
    pc: u64,
    mem: Vec<u8>,
    /// Bytes at the entry point, so the caller can see the first instruction.
    pub entry: u64,
}

/// Why a step failed (distinct from a Halt, which is a normal stop).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Fault {
    /// The address is not backed by the machine's memory.
    OutOfBounds(u64),
    /// `ecall`/`ebreak` requested a halt.
    Halt(Halt),
}

impl Machine {
    /// A machine with `mem_size` zero-initialised bytes.
    pub fn new(mem_size: usize, entry: u64) -> Self {
        Machine {
            regs: [0; 32],
            pc: entry,
            mem: alloc::vec![0u8; mem_size],
            entry,
        }
    }

    pub fn reg(&self, i: usize) -> u64 {
        if i == 0 {
            0
        } else {
            self.regs[i]
        }
    }

    fn set(&mut self, i: usize, v: u64) {
        if i != 0 {
            self.regs[i] = v;
        }
    }

    pub fn pc(&self) -> u64 {
        self.pc
    }

    /// Load a little-endian u32 from `addr`.
    pub fn load_u32(&self, addr: u64) -> Result<u32, Fault> {
        let a = self.index(addr, 4)?;
        Ok(u32::from_le_bytes([
            self.mem[a],
            self.mem[a + 1],
            self.mem[a + 2],
            self.mem[a + 3],
        ]))
    }

    /// Load a little-endian u64 from `addr`.
    pub fn load_u64(&self, addr: u64) -> Result<u64, Fault> {
        let a = self.index(addr, 8)?;
        let mut b = [0u8; 8];
        b.copy_from_slice(&self.mem[a..a + 8]);
        Ok(u64::from_le_bytes(b))
    }

    pub fn store_u32(&mut self, addr: u64, v: u32) -> Result<(), Fault> {
        let a = self.index(addr, 4)?;
        self.mem[a..a + 4].copy_from_slice(&v.to_le_bytes());
        Ok(())
    }

    pub fn store_u64(&mut self, addr: u64, v: u64) -> Result<(), Fault> {
        let a = self.index(addr, 8)?;
        self.mem[a..a + 8].copy_from_slice(&v.to_le_bytes());
        Ok(())
    }

    /// Copy `bytes` into memory at `addr`.
    pub fn write_bytes(&mut self, addr: u64, bytes: &[u8]) -> Result<(), Fault> {
        let a = self.index(addr, bytes.len() as u64)?;
        self.mem[a..a + bytes.len()].copy_from_slice(bytes);
        Ok(())
    }

    /// Read `len` bytes at `addr`.
    pub fn read_bytes(&self, addr: u64, len: usize) -> Result<&[u8], Fault> {
        let a = self.index(addr, len as u64)?;
        Ok(&self.mem[a..a + len])
    }

    fn index(&self, addr: u64, len: u64) -> Result<usize, Fault> {
        let end = addr.checked_add(len).ok_or(Fault::OutOfBounds(addr))?;
        if end > self.mem.len() as u64 {
            return Err(Fault::OutOfBounds(addr));
        }
        Ok(addr as usize)
    }

    /// Execute at most `fuel` instructions; stop on a halt or a fault.
    ///
    /// Returns the halt reason. A `Trap` also covers an unimplemented opcode —
    /// the emulator is a checker for the small statically-linked programs this
    /// project runs, not a general simulator, and it fails closed.
    pub fn run(&mut self, fuel: u64) -> Halt {
        let mut left = fuel;
        loop {
            if left == 0 {
                return Halt::OutOfFuel;
            }
            left -= 1;
            match self.step() {
                Ok(()) => {}
                Err(Fault::Halt(h)) => return h,
                Err(Fault::OutOfBounds(_)) => return Halt::Trap,
            }
        }
    }

    /// Execute one instruction.
    pub fn step(&mut self) -> Result<(), Fault> {
        let insn = self.load_u32(self.pc)?;
        // RVC (compressed) is out of scope: a 16-bit encoding shows up as an
        // instruction whose low two bits are not 11.
        if insn & 0b11 != 0b11 {
            return Err(Fault::Halt(Halt::Trap));
        }
        let rd = ((insn >> 7) & 0x1f) as usize;
        let funct3 = (insn >> 12) & 0x7;
        let rs1 = ((insn >> 15) & 0x1f) as usize;
        let rs2 = ((insn >> 20) & 0x1f) as usize;
        let funct7 = (insn >> 25) & 0x7f;
        let opcode = insn & 0x7f;

        let imm_i = ((insn as i32) >> 20) as i64 as u64;
        let imm_s = {
            let lo = (insn >> 7) & 0x1f;
            let hi = (insn >> 25) & 0x7f;
            let v = (hi << 5) | lo;
            (((v << 20) as i32) >> 20) as i64 as u64
        };
        let imm_b = {
            let b11 = (insn >> 7) & 1;
            let b4_1 = (insn >> 8) & 0xf;
            let b10_5 = (insn >> 25) & 0x3f;
            let b12 = (insn >> 31) & 1;
            let v = (b12 << 12) | (b11 << 11) | (b10_5 << 5) | (b4_1 << 1);
            (((v << 19) as i32) >> 19) as i64 as u64
        };
        let imm_u = ((insn & 0xfffff000) as i32) as i64 as u64;
        let imm_j = {
            let b20 = (insn >> 31) & 1;
            let b10_1 = (insn >> 21) & 0x3ff;
            let b11 = (insn >> 20) & 1;
            let b19_12 = (insn >> 12) & 0xff;
            let v = (b20 << 20) | (b19_12 << 12) | (b11 << 11) | (b10_1 << 1);
            (((v << 11) as i32) >> 11) as i64 as u64
        };

        match opcode {
            // LUI
            0x37 => {
                self.set(rd, imm_u);
                self.pc += 4;
            }
            // AUIPC
            0x17 => {
                self.set(rd, self.pc.wrapping_add(imm_u));
                self.pc += 4;
            }
            // JAL
            0x6f => {
                self.set(rd, self.pc + 4);
                self.pc = self.pc.wrapping_add(imm_j);
            }
            // JALR
            0x67 => {
                let t = self.reg(rs1).wrapping_add(imm_i) & !1;
                self.set(rd, self.pc + 4);
                self.pc = t;
            }
            // BRANCH
            0x63 => {
                let a = self.reg(rs1);
                let b = self.reg(rs2);
                let take = match funct3 {
                    0 => a == b,
                    1 => a != b,
                    4 => (a as i64) < (b as i64),
                    5 => (a as i64) >= (b as i64),
                    6 => a < b,
                    7 => a >= b,
                    _ => return Err(Fault::Halt(Halt::Trap)),
                };
                self.pc = if take {
                    self.pc.wrapping_add(imm_b)
                } else {
                    self.pc + 4
                };
            }
            // LOAD
            0x03 => {
                let addr = self.reg(rs1).wrapping_add(imm_i);
                let v = match funct3 {
                    0 => self.load_u8(addr)? as i8 as i64 as u64,
                    1 => self.load_u16(addr)? as i16 as i64 as u64,
                    2 => self.load_u32(addr)? as i32 as i64 as u64,
                    3 => self.load_u64(addr)?,
                    4 => self.load_u8(addr)? as u64,
                    5 => self.load_u16(addr)? as u64,
                    6 => self.load_u32(addr)? as u64,
                    _ => return Err(Fault::Halt(Halt::Trap)),
                };
                self.set(rd, v);
                self.pc += 4;
            }
            // STORE
            0x23 => {
                let addr = self.reg(rs1).wrapping_add(imm_s);
                let v = self.reg(rs2);
                match funct3 {
                    0 => self.store_u8(addr, v as u8)?,
                    1 => self.store_u16(addr, v as u16)?,
                    2 => self.store_u32(addr, v as u32)?,
                    3 => self.store_u64(addr, v)?,
                    _ => return Err(Fault::Halt(Halt::Trap)),
                }
                self.pc += 4;
            }
            // OP-IMM
            0x13 => {
                let a = self.reg(rs1);
                let sh = (insn >> 20) & 0x3f;
                let v = match funct3 {
                    0 => a.wrapping_add(imm_i),                // addi
                    1 => a << (sh & 63),                       // slli
                    2 => ((a as i64) < (imm_i as i64)) as u64, // slti
                    3 => (a < imm_i) as u64,                   // sltiu (unsigned)
                    4 => a ^ imm_i,                            // xori
                    5 => {
                        if (insn >> 30) & 1 == 1 {
                            (a as i64 >> (sh & 63)) as u64 // srai
                        } else {
                            a >> (sh & 63) // srli
                        }
                    }
                    6 => a | imm_i, // ori
                    7 => a & imm_i, // andi
                    _ => return Err(Fault::Halt(Halt::Trap)),
                };
                self.set(rd, v);
                self.pc += 4;
            }
            // OP (R-type + M extension)
            0x33 => {
                let a = self.reg(rs1);
                let b = self.reg(rs2);
                let v = if funct7 == 1 {
                    // M extension. `mulh*` are the high 64 bits of a 128-bit
                    // product: use u128/i128 here, never a shift by 64.
                    match funct3 {
                        0 => a.wrapping_mul(b), // mul
                        1 => {
                            // mulh (signed × signed)
                            let p = (a as i64 as i128).wrapping_mul(b as i64 as i128);
                            (p >> 64) as u64
                        }
                        2 => {
                            // mulhsu (signed × unsigned)
                            let p = (a as i64 as i128).wrapping_mul(b as u128 as i128);
                            (p >> 64) as u64
                        }
                        3 => {
                            // mulhu (unsigned × unsigned)
                            let p = (a as u128).wrapping_mul(b as u128);
                            (p >> 64) as u64
                        }
                        4 => {
                            // div: RISC-V returns -1 on divide by zero, and the
                            // signed overflow case (MIN / -1) leaves MIN.
                            if b == 0 {
                                u64::MAX
                            } else if a == i64::MIN as u64 && b == u64::MAX {
                                i64::MIN as u64
                            } else {
                                ((a as i64).wrapping_div(b as i64)) as u64
                            }
                        }
                        5 => {
                            if b == 0 {
                                u64::MAX
                            } else {
                                a / b
                            }
                        }
                        6 => {
                            // rem
                            if b == 0 {
                                a
                            } else if a == i64::MIN as u64 && b == u64::MAX {
                                0
                            } else {
                                ((a as i64).wrapping_rem(b as i64)) as u64
                            }
                        }
                        7 => {
                            if b == 0 {
                                a
                            } else {
                                a % b
                            }
                        }
                        _ => return Err(Fault::Halt(Halt::Trap)),
                    }
                } else {
                    match (funct3, funct7) {
                        (0, 0x20) => a.wrapping_sub(b),
                        (0, 0) => a.wrapping_add(b),
                        (1, 0) => a << (b & 63),
                        (2, 0) => ((a as i64) < (b as i64)) as u64,
                        (3, 0) => (a < b) as u64,
                        (4, 0) => a ^ b,
                        (5, 0x20) => (a as i64 >> (b & 63)) as u64,
                        (5, 0) => a >> (b & 63),
                        (6, 0) => a | b,
                        (7, 0) => a & b,
                        _ => return Err(Fault::Halt(Halt::Trap)),
                    }
                };
                self.set(rd, v);
                self.pc += 4;
            }
            // MISC-MEM (fence): a no-op in a single-hart emulator
            0x0f => {
                self.pc += 4;
            }
            // SYSTEM
            0x73 => {
                let imm = (insn >> 20) & 0xfff;
                match imm {
                    // ECALL
                    0 => {
                        let code = self.reg(17); // a7
                        if code == 93 {
                            return Err(Fault::Halt(Halt::Exit(self.reg(10))));
                        }
                        return Err(Fault::Halt(Halt::Trap));
                    }
                    // EBREAK
                    1 => return Err(Fault::Halt(Halt::Trap)),
                    _ => {
                        // CSR reads (cycle/time) are deterministic zeros here.
                        self.set(rd, 0);
                        self.pc += 4;
                    }
                }
            }
            _ => return Err(Fault::Halt(Halt::Trap)),
        }
        Ok(())
    }

    fn load_u8(&self, addr: u64) -> Result<u8, Fault> {
        let a = self.index(addr, 1)?;
        Ok(self.mem[a])
    }

    fn load_u16(&self, addr: u64) -> Result<u16, Fault> {
        let a = self.index(addr, 2)?;
        Ok(u16::from_le_bytes([self.mem[a], self.mem[a + 1]]))
    }

    fn store_u8(&mut self, addr: u64, v: u8) -> Result<(), Fault> {
        let a = self.index(addr, 1)?;
        self.mem[a] = v;
        Ok(())
    }

    fn store_u16(&mut self, addr: u64, v: u16) -> Result<(), Fault> {
        let a = self.index(addr, 2)?;
        self.mem[a..a + 2].copy_from_slice(&v.to_le_bytes());
        Ok(())
    }
}

/// A parsed ELF64 little-endian executable: the loadable segments and the entry
/// point. Only the fields the emulator needs are decoded.
pub struct Elf {
    pub entry: u64,
    pub segments: Vec<(u64, Vec<u8>, u64)>, // (vaddr, bytes, memsz)
}

impl Elf {
    /// Parse an ELF64 LE executable. Returns `None` on anything unexpected —
    /// the emulator is a fail-closed checker, not a general loader.
    pub fn parse(bytes: &[u8]) -> Option<Elf> {
        if bytes.len() < 64 || &bytes[0..4] != b"\x7fELF" {
            return None;
        }
        if bytes[4] != 2 || bytes[5] != 1 {
            // 64-bit, little-endian only
            return None;
        }
        let e_entry = rd_u64(bytes, 0x18)?;
        let e_phoff = rd_u64(bytes, 0x20)?;
        let e_phentsize = rd_u16(bytes, 0x36)? as usize;
        let e_phnum = rd_u16(bytes, 0x38)? as usize;

        let mut segments = Vec::new();
        for i in 0..e_phnum {
            let off = e_phoff as usize + i * e_phentsize;
            let p_type = rd_u32(bytes, off)?;
            if p_type != 1 {
                continue; // not PT_LOAD
            }
            let p_offset = rd_u64(bytes, off + 8)? as usize;
            let p_vaddr = rd_u64(bytes, off + 16)?;
            let p_filesz = rd_u64(bytes, off + 32)? as usize;
            let p_memsz = rd_u64(bytes, off + 40)?;
            let end = p_offset.checked_add(p_filesz)?;
            if end > bytes.len() {
                return None;
            }
            segments.push((p_vaddr, bytes[p_offset..end].to_vec(), p_memsz));
        }
        Some(Elf {
            entry: e_entry,
            segments,
        })
    }

    /// The highest byte address a segment reaches, for sizing machine memory.
    pub fn image_end(&self) -> u64 {
        self.segments
            .iter()
            .map(|(v, _, m)| v.saturating_add(*m))
            .max()
            .unwrap_or(0)
    }

    /// Load the segments into a machine whose memory starts at address 0.
    pub fn load(&self, machine: &mut Machine) -> Result<(), Fault> {
        for (vaddr, bytes, _memsz) in &self.segments {
            machine.write_bytes(*vaddr, bytes)?;
        }
        Ok(())
    }
}

fn rd_u16(b: &[u8], o: usize) -> Option<u16> {
    let s = b.get(o..o + 2)?;
    Some(u16::from_le_bytes([s[0], s[1]]))
}

fn rd_u32(b: &[u8], o: usize) -> Option<u32> {
    let s = b.get(o..o + 4)?;
    Some(u32::from_le_bytes([s[0], s[1], s[2], s[3]]))
}

fn rd_u64(b: &[u8], o: usize) -> Option<u64> {
    let s = b.get(o..o + 8)?;
    let mut a = [0u8; 8];
    a.copy_from_slice(s);
    Some(u64::from_le_bytes(a))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Assemble `addi x1, x0, N; mul x1, x1, x1; ...` style words directly:
    /// 0x013 = OP-IMM addi, 0x033 = OP.
    fn addi(rd: u32, rs1: u32, imm: i32) -> u32 {
        (0x13) | (rd << 7) | (rs1 << 15) | (((imm as u32) & 0xfff) << 20)
    }
    fn lui(rd: u32, imm20: u32) -> u32 {
        (0x37) | (rd << 7) | (imm20 << 12)
    }
    fn mul_op(rd: u32, rs1: u32, rs2: u32, funct3: u32) -> u32 {
        (0x33) | (rd << 7) | (funct3 << 12) | (rs1 << 15) | (rs2 << 20) | (1 << 25)
    }
    fn op(rd: u32, rs1: u32, rs2: u32, funct3: u32, funct7: u32) -> u32 {
        (0x33) | (rd << 7) | (funct3 << 12) | (rs1 << 15) | (rs2 << 20) | (funct7 << 25)
    }
    fn ecall() -> u32 {
        0x73
    }

    fn run(prog: &[u32]) -> Halt {
        let mut m = Machine::new(0x1000, 0);
        let mut bytes = Vec::new();
        for w in prog {
            bytes.extend_from_slice(&w.to_le_bytes());
        }
        m.write_bytes(0, &bytes).unwrap();
        m.run(100_000)
    }

    #[test]
    fn mul_extension() {
        // x1 = 6, x2 = 7, x3 = mul x1,x2 -> 42; a7=93; ecall
        let prog = [
            addi(1, 0, 6),
            addi(2, 0, 7),
            mul_op(3, 1, 2, 0), // mul
            addi(17, 0, 93),
            addi(10, 3, 0), // a0 = x3
            ecall(),
        ];
        assert_eq!(run(&prog), Halt::Exit(42));
    }

    #[test]
    fn mulh_uses_128_bit_product() {
        // x1 = 0xffffffffffffffff (lui then addi -1), x2 = 2, mulhu -> 1
        let prog = [
            lui(1, 0xfffff),
            addi(1, 1, -1), // x1 = -1 (0xffff...f)
            addi(2, 0, 2),
            mul_op(3, 1, 2, 3), // mulhu: high 64 of (2^64-1)*2 = 1
            addi(17, 0, 93),
            addi(10, 3, 0),
            ecall(),
        ];
        assert_eq!(run(&prog), Halt::Exit(1));
    }

    #[test]
    fn div_by_zero_matches_riscv() {
        // div x, 0 -> -1 (all ones); check via a0 = 1 if x3 == 0xffff...
        let prog = [
            addi(1, 0, 5),
            addi(2, 0, 0),
            mul_op(3, 1, 2, 5), // div -> all ones
            addi(4, 0, -1),
            op(5, 3, 4, 4, 0), // xor
            addi(17, 0, 93),
            addi(10, 5, 0), // 0 if equal
            ecall(),
        ];
        assert_eq!(run(&prog), Halt::Exit(0));
    }

    #[test]
    fn branch_and_negative_immediate() {
        // x1 = -1 (lui+addi), blt x1 < x0 -> taken, a0 = 7
        let branch = |funct3: u32, rs1: u32, rs2: u32, off: i32| -> u32 {
            let v = (off as u32) & 0x1fff;
            let b12 = (v >> 12) & 1;
            let b11 = (v >> 11) & 1;
            let b10_5 = (v >> 5) & 0x3f;
            let b4_1 = (v >> 1) & 0xf;
            (0x63)
                | (funct3 << 12)
                | (rs1 << 15)
                | (rs2 << 20)
                | (b4_1 << 8)
                | (b10_5 << 25)
                | (b11 << 7)
                | (b12 << 31)
        };
        let prog = [
            lui(1, 0xfffff),
            addi(1, 1, -1),     // x1 = -1
            branch(4, 1, 0, 8), // blt x1, x0, +8
            addi(10, 0, 1),     // skipped
            addi(10, 0, 7),     // a0 = 7
            addi(17, 0, 93),
            ecall(),
        ];
        assert_eq!(run(&prog), Halt::Exit(7));
    }

    #[test]
    fn unknown_opcode_traps() {
        assert_eq!(run(&[0x0000_0000]), Halt::Trap);
    }
}
