//! Host for the RV64-by-emulation Ziren guest.
//!
//! Reads an RV64IM ELF, hands it to the guest (which runs it in `rv64-emu`), and
//! reports the committed `(ok, exit code)`. With `ZIREN_PROVE=1` it also proves
//! and natively verifies.
use zkm_sdk::{include_elf, ProverClient, ZKMStdin};

const ELF: &[u8] = include_elf!("attest-rv64-guest");

fn main() {
    let path = std::env::args()
        .nth(1)
        .expect("usage: attest-rv64-host <rv64.elf>");
    let bytes = std::fs::read(&path).expect("read ELF");
    let fuel: u64 = std::env::var("FUEL")
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(10_000_000);

    let mut stdin = ZKMStdin::new();
    stdin.write(&fuel);
    stdin.write(&bytes);

    let client = ProverClient::new();
    let (pk, vk) = client.setup(ELF);
    let (pv, report) = client.execute(ELF, &stdin).run().expect("execute");
    let committed = pv.to_vec();
    let ok = committed.first().copied().unwrap_or(0);
    let code = if committed.len() >= 9 {
        u64::from_le_bytes(committed[1..9].try_into().unwrap())
    } else {
        0
    };
    println!(
        "rv64-by-emulation: ok={} exit={} instructions={} ({} bytes)",
        ok,
        code,
        report.total_instruction_count(),
        bytes.len()
    );

    if std::env::var_os("ZIREN_PROVE").is_some() {
        let proof = client.prove(&pk, stdin).compressed().run().expect("prove");
        client.verify(&proof, &vk).expect("verify");
        println!("proved and verified");
    }
}
