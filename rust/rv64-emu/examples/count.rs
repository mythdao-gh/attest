// Count rv64 instructions executed for an ELF (native, no zkVM).
fn main() {
    let path = std::env::args().nth(1).expect("usage: count <rv64.elf>");
    let bytes = std::fs::read(&path).expect("read");
    let elf = rv64_emu::Elf::parse(&bytes).expect("parse");
    let mut m = rv64_emu::Machine::new((elf.image_end() as usize).max(0x20000) + 0x1000, elf.entry);
    elf.load(&mut m).expect("load");
    let mut n: u64 = 0;
    loop {
        n += 1;
        match m.step() {
            Ok(()) => {}
            Err(_) => break,
        }
        if n > 100_000_000 { break; }
    }
    println!("rv64 instructions: {n}");
}
