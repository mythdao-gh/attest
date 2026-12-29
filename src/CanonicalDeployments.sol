// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title CanonicalDeployments — addresses of the link's canonical deployments
///        (one copy of each stateless third-party contract across the link).
///
/// The source of truth is `mythdao-gh/deploy`'s `canonical.json`
/// (`mythdao-deploy.canonical.v1`, keyed by contract). This file mirrors the
/// entries consumers pin; `canonical check` in that repo verifies the chain
/// state against it (code hash, the terminal's own kernel table and
/// `verifierProgramHash`, the `plainCode` scan, permissionless salts).
///
/// **A `PENDING` address is counterfactual**: it is computed from the profile
/// plan (permissionless CreateX CREATE3 salts, so the same on every chain) and
/// is NOT yet in chain state. Consumers may pin it — the address is fixed —
/// but a call to it returns no code until the broadcast happens. Check state
/// with `canonical check`; a `pending (not yet deployed)` row is fail-closed.
library CanonicalDeployments {
    /// @notice EIP-7997 deterministic factory (CREATE2/CREATE3), 69-byte runtime,
    ///         the same on every EVM chain.
    address internal constant EIP7997_FACTORY = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    /// @notice CreateX — CREATE2/CREATE3 with a salt guard; identical runtime
    ///         on all six link chains.
    address internal constant CREATEX = 0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed;

    /// @notice Multicall3 — canonical, same address everywhere.
    address internal constant MULTICALL3 = 0xcA11bde05977b3631167028862bE2a173976CA11;

    /// @notice ERC-4337 EntryPoint v0.7.
    address internal constant ENTRYPOINT_V07 = 0x0000000071727De22E5E9d8BAf0edAc6f37da032;

    /// @notice Permit2 (recorded; per-chain runtimes differ, not yet in the registry).
    address internal constant PERMIT2 = 0x000000000022D473030F116dDEE9F6B43aC78BA3;

    // ── the Ziren compact-shrink profile on Ziren 5f6b89a (v2.2.1) ──────────

    /// @notice The generated `CompiledTerminalVerifier` for the 5f6b89a profile:
    ///         37 immutable kernel modules, WHIR tail and closing module pinned in
    ///         its constructor. **PENDING** — counterfactual until the 40-tx
    ///         CreateX broadcast lands; `verify(...)` returns false (no code)
    ///         before then. Registry key: zien compact-shrink at rev 5f6b89a.
    address internal constant ZIREN_COMPACT_SHRINK_5F6B89A =
        0x0938CBe39656a4589C1Ae9186cf39f2354F8c956;

    /// @notice `setRoot` over the 37 kernel `(address, codeHash)` pairs the
    ///         terminal's kernel table points at.
    bytes32 internal constant ZIREN_5F6B89A_SET_ROOT_KERNELS =
        0x2e0154f3e52c89639dc8f84c0ad64e7b5165df9eb42ed8017a343fbb9ccf08da;

    /// @notice `VERIFIER_HASH`'s program hash (readable as
    ///         `verifierProgramHash()`): one per Ziren version and build.
    bytes32 internal constant ZIREN_5F6B89A_VERIFIER_PROGRAM_HASH =
        0x4ccbd8f37bcf07912a024210c2036dfb9e22a086122d1a75a06ed8fea969f960;

    /// @notice The recursion root (`vk_root`) compiled into the verifier.
    bytes32 internal constant ZIREN_5F6B89A_RECURSION_ROOT =
        0x00e57ad05d9590202a6fad7018ae6b2a7a596262474ed35f60969bc842013cd5;
}
