// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IAttestationVerifier} from "./IAttestationVerifier.sol";
import {CanonicalDeployments} from "./CanonicalDeployments.sol";

/// @notice The generated Ziren compact-shrink terminal's entrypoint:
///         `verifyProof(programVKey, publicValues, proofBytes)` (the
///         `IZKMVerifier` / `IZkVerifier` surface; `proofBytes` is the 4-byte
///         `VERIFIER_HASH` selector followed by the wire packet, and the public
///         values digest is `sha256(publicValues)`). It reverts on an invalid
///         proof.
interface IZirenCompactShrinkTerminal {
    function verifyProof(
        bytes32 programVKey,
        bytes calldata publicValues,
        bytes calldata proofBytes
    ) external view;
}

/// @title ZirenCompactShrinkAttestationVerifier — a hash-based backend for the hub.
///
/// The outer aggregator proof is a Ziren compact shrink (WHIR/Keccak-256,
/// no pairing, no trusted setup). The aggregator guest commits one value — the
/// `batchDigest` — with `commit_slice`, so Ziren's public values are the 32 raw
/// bytes of the digest and the terminal computes `sha256(publicValues)` itself.
///
/// By default the adapter points at the **canonical** terminal
/// (`CanonicalDeployments.ZIREN_COMPACT_SHRINK_5F6B89A`), the one deployment
/// every consumer shares (see `mythdao-gh/deploy`'s `canonical.json`). It takes
/// the terminal address in the constructor only so a test (or a future profile)
/// can override it. `programVKey` is the *aggregator* guest's verifying key
/// (distinct from any inner program's, and per-consumer).
contract ZirenCompactShrinkAttestationVerifier is IAttestationVerifier {
    IZirenCompactShrinkTerminal public immutable terminal;
    /// @notice Verifying key of the aggregator guest ELF.
    bytes32 public immutable programVKey;

    /// @param terminal_ the compact-shrink terminal; pass address(0) for the
    ///        canonical one (`CanonicalDeployments.ZIREN_COMPACT_SHRINK_5F6B89A`).
    ///        Note: that address is **pending** until the 40-tx broadcast lands;
    ///        while it has no code every `verify` returns false (see below), so
    ///        "attestation fails" during the wait is expected, not a proof bug.
    /// @param programVKey_ the aggregator guest's program key.
    constructor(IZirenCompactShrinkTerminal terminal_, bytes32 programVKey_) {
        terminal = address(terminal_) == address(0)
            ? IZirenCompactShrinkTerminal(CanonicalDeployments.ZIREN_COMPACT_SHRINK_5F6B89A)
            : terminal_;
        programVKey = programVKey_;
    }

    /// @inheritdoc IAttestationVerifier
    /// @param batchDigest the hub's set commitment (32 bytes).
    /// @param attestation the compact-shrink packet, including the 4-byte
    ///        `VERIFIER_HASH` selector and the Ziren packet that follows it.
    function verify(bytes32 batchDigest, bytes calldata attestation) external view returns (bool) {
        // Fail closed on a terminal with no code (the pending canonical address,
        // or address(0)). solc 0.8.37 does emit an EXTCODESIZE check for a
        // high-level external call — including at a `try` site, where it reverts
        // *outside* the catch — but that is a compiler implementation detail we
        // should not depend on: a low-level call to a codeless address returns
        // `ok == true`, and a catch would turn that into a wrong answer. Make the
        // failure explicit.
        if (address(terminal).code.length == 0) return false;

        // The guest commits the 32 raw bytes of the digest; the terminal
        // computes sha256 of the public values it is handed. Call the terminal's
        // own `verifyProof`, so no duplicate digest/selector logic lives here.
        try terminal.verifyProof(programVKey, abi.encodePacked(batchDigest), attestation) {
            return true;
        } catch {
            // a revert (wrong program key, bad selector, invalid proof) is a
            // rejection, not a bubble: the hub treats false as "not attested".
            return false;
        }
    }
}
