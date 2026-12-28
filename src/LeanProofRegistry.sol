// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IAttestationVerifier} from "./IAttestationVerifier.sol";
import {EscrowCore} from "escrow/escrow/EscrowCore.sol";
import {IEscrow, IEscrowCondition, EscrowTerms, EscrowState} from "escrow/escrow/IEscrow.sol";

/// @title LeanProofRegistry — pay for a Lean proof checked by the canonical kernel.
///
/// The artifact is a Lean **export** (lean4export NDJSON) plus the canonical
/// checker's verdict. The checker itself runs **inside a zkVM**; the outer proof
/// is verified through `AttestationHub` (attest), and this contract maps a task's
/// pinned statement to an escrowed payout.
///
/// ## Escrow (E-3 migration)
///
/// The task escrow is the common `EscrowCore` protocol, in this contract's own
/// ERC-7201 slot (`mythdao.escrow.attest.leanProofRegistry.v1`). `openTask` opens
/// an escrow (id = the `taskId`), its condition is the attestation check (the hub
/// attests the statement and the export is available), `claim` settles it, and
/// `refund` refunds it after the deadline. `taskOf` reads the escrow state, plus
/// the task's pinned statement.
///
/// A task pays out when:
///   1. the hub attests `(programId = checker image, statementDigest)` — the
///      kernel accepted the export; and
///   2. the export's bytes are available (a DataRegistry record is available).
contract LeanProofRegistry is EscrowCore {
    /// @notice The task's pinned data (the escrow holds the funds and life-cycle).
    struct Task {
        bytes32 statementDigest; // pinned: what must be proved
        address author; // who gets paid (the escrow's payee)
        bool exists;
    }

    /// @notice The hub that holds attestations of the checker's verdict.
    address public hub;
    /// @notice The checker program id (`programId` in the hub).
    bytes32 public checkerProgramId;
    /// @notice Optional data registry (PR-1) to check export availability.
    address public dataRegistry;

    mapping(bytes32 taskId => Task) private _tasks;
    uint256 public taskCount;

    event TaskOpened(bytes32 indexed taskId, bytes32 statementDigest, address author, uint256 escrow, uint64 deadline);
    event TaskPaid(bytes32 indexed taskId, address author, uint256 amount);
    event TaskRefunded(bytes32 indexed taskId, address funder, uint256 amount);

    error EmptyStatement();
    error EscrowRequired();
    error TaskExists(bytes32 taskId);
    error UnknownTask(bytes32 taskId);
    error NotAttested(bytes32 programId, bytes32 statementDigest);
    error ExportUnavailable(bytes32 commitmentId);
    error NotAuthor();

    /// @dev ERC-7201 namespace fixed by the escrow plan (slot pinned in tests).
    function _escrowNamespace() internal pure override returns (string memory) {
        return "mythdao.escrow.attest.leanProofRegistry.v1";
    }

    constructor(address hub_, bytes32 checkerProgramId_, address dataRegistry_) {
        hub = hub_;
        checkerProgramId = checkerProgramId_;
        dataRegistry = dataRegistry_;
    }

    /// @notice Open a task: pin the statement, the author, and the escrow.
    function openTask(bytes32 taskId, bytes32 statementDigest, address author, uint64 deadline)
        external
        payable
        returns (bytes32)
    {
        if (statementDigest == bytes32(0)) revert EmptyStatement();
        if (msg.value == 0) revert EscrowRequired();
        if (_tasks[taskId].exists) revert TaskExists(taskId);
        _tasks[taskId] = Task({statementDigest: statementDigest, author: author, exists: true});
        taskCount++;
        // the escrow: token 0 (native ETH), payee = author, condition = the
        // attestation check (this contract), partial = false, deadline.
        _open(
            taskId,
            EscrowTerms({
                token: address(0),
                payee: author,
                condition: address(this),
                deadline: deadline,
                partialDraw: false,
                spender: address(0)
            }),
            msg.sender,
            msg.value,
            hex""
        );
        emit TaskOpened(taskId, statementDigest, author, msg.value, deadline);
        return taskId;
    }

    /// @notice Pay the author once the kernel's verdict is attested and (when a
    ///         registry is configured) the export is available.
    /// @param exportCommitmentId the export's availability id (0 = skip)
    function claim(bytes32 taskId, bytes32 exportCommitmentId) external {
        Task storage t = _tasks[taskId];
        if (!t.exists) revert UnknownTask(taskId);
        EscrowState memory s = _escrowState(taskId);
        if (s.status != 1) revert AlreadySettled(taskId);
        if (!_isAttested(t.statementDigest)) revert NotAttested(checkerProgramId, t.statementDigest);
        if (exportCommitmentId != bytes32(0) && dataRegistry != address(0)) {
            if (!_isAvailable(exportCommitmentId)) revert ExportUnavailable(exportCommitmentId);
        }
        // the condition is this contract's attestation check (see isSatisfied)
        _settle(taskId, abi.encode(exportCommitmentId));
        emit TaskPaid(taskId, t.author, s.amount);
    }

    /// @notice Reclaim the escrow after the deadline if the task was never paid.
    function refundTask(bytes32 taskId) external {
        Task storage t = _tasks[taskId];
        if (!t.exists) revert UnknownTask(taskId);
        EscrowState memory s = _escrowState(taskId);
        if (s.status != 1) revert AlreadySettled(taskId);
        if (block.timestamp < s.terms.deadline) revert TooEarly(s.terms.deadline);
        _refund(taskId);
        emit TaskRefunded(taskId, s.payer, s.amount);
    }

    // ── the condition: the attestation check ───────────────────────────────

    /// @dev The escaped condition (`IEscrowCondition.isSatisfied`) is this contract itself: a task settles to its author
    ///      when the hub attests the statement and (with a registry) the export
    ///      is available. `proof` = abi.encode(bytes32 exportCommitmentId).
    function isSatisfied(bytes32 escrowId, bytes calldata proof) external view returns (bool) {
        Task storage t = _tasks[escrowId];
        if (!t.exists) return false;
        if (!_isAttested(t.statementDigest)) return false;
        bytes32 exportCommitmentId = proof.length >= 32 ? abi.decode(proof, (bytes32)) : bytes32(0);
        if (exportCommitmentId != bytes32(0) && dataRegistry != address(0)) {
            if (!_isAvailable(exportCommitmentId)) return false;
        }
        return true;
    }

    // ── views ──────────────────────────────────────────────────────────────

    /// @notice The task's pinned data (the escrow state is `_escrowState(taskId)`).
    function taskOf(bytes32 taskId) external view returns (Task memory) {
        return _tasks[taskId];
    }

    function statementIdOf(bytes32 taskId) public view returns (bytes32) {
        return keccak256(abi.encode(checkerProgramId, _tasks[taskId].statementDigest));
    }

    function _isAttested(bytes32 statementDigest) internal view returns (bool) {
        (bool ok, bytes memory ret) = hub.staticcall(
            abi.encodeWithSignature("isAttested(bytes32,bytes32)", checkerProgramId, statementDigest)
        );
        if (!ok || ret.length < 32) return false;
        return abi.decode(ret, (bool));
    }

    function _isAvailable(bytes32 commitmentId) internal view returns (bool) {
        (bool ok, bytes memory ret) =
            dataRegistry.staticcall(abi.encodeWithSignature("isAvailable(bytes32)", commitmentId));
        if (!ok || ret.length < 32) return false;
        return abi.decode(ret, (bool));
    }

}
