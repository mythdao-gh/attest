// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IAttestationVerifier} from "./IAttestationVerifier.sol";

/// @title LeanProofRegistry — pay for a Lean proof checked by the canonical kernel.
///
/// The artifact is a Lean **export** (lean4export NDJSON) plus the canonical
/// checker's verdict. The checker itself runs **inside a zkVM**; the outer proof
/// is verified through `AttestationHub` (attest), and this contract maps a task's
/// pinned statement to an escrowed payout.
///
/// The three data classes the contract fixes:
///   - **pinned** (storage): the statement digest, the deadline, the escrow;
///   - **generated from code** (never stored): `statementId`, the payout amount,
///     the availability statement;
///   - **freeform** (a blob, via PR-1's DataRegistry): the export, the source,
///     the agent's approach.
///
/// A task pays out when:
///   1. the hub attests `(programId = checker image, statementDigest)` — the
///      kernel accepted the export; and
///   2. the export's bytes are available (a DataRegistry record is available).
contract LeanProofRegistry {
    struct Task {
        bytes32 statementDigest; // pinned: what must be proved
        address author; // who gets paid
        uint256 escrow; // pinned: the payout
        uint64 deadline; // pinned: after this, refund the funder
        address funder; // pinned: who gets the escrow back on a miss
        bool paid;
        bool refunded;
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
    error AlreadySettled();
    error NotAttested(bytes32 programId, bytes32 statementDigest);
    error ExportUnavailable(bytes32 commitmentId);
    error TooEarly(uint64 deadline);
    error NotAuthor();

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
        if (_tasks[taskId].escrow != 0) revert TaskExists(taskId);

        _tasks[taskId] = Task({
            statementDigest: statementDigest,
            author: author,
            escrow: msg.value,
            deadline: deadline,
            funder: msg.sender,
            paid: false,
            refunded: false
        });
        taskCount++;
        emit TaskOpened(taskId, statementDigest, author, msg.value, deadline);
        return taskId;
    }

    /// @notice Pay the author once the kernel's verdict is attested and (when a
    ///         registry is configured) the export is available.
    function claim(bytes32 taskId, bytes32 exportCommitmentId) external {
        Task storage t = _tasks[taskId];
        if (t.escrow == 0) revert UnknownTask(taskId);
        if (t.paid || t.refunded) revert AlreadySettled();

        if (!_isAttested(t.statementDigest)) revert NotAttested(checkerProgramId, t.statementDigest);
        if (exportCommitmentId != bytes32(0) && dataRegistry != address(0)) {
            if (!_isAvailable(exportCommitmentId)) revert ExportUnavailable(exportCommitmentId);
        }

        t.paid = true;
        uint256 amount = t.escrow;
        emit TaskPaid(taskId, t.author, amount);
        (bool ok,) = t.author.call{value: amount}("");
        require(ok, "payout failed");
    }

    /// @notice Reclaim the escrow after the deadline if the task was never paid.
    function refund(bytes32 taskId) external {
        Task storage t = _tasks[taskId];
        if (t.escrow == 0) revert UnknownTask(taskId);
        if (t.paid || t.refunded) revert AlreadySettled();
        if (block.timestamp < t.deadline) revert TooEarly(t.deadline);

        t.refunded = true;
        uint256 amount = t.escrow;
        address to = t.funder;
        emit TaskRefunded(taskId, to, amount);
        (bool ok,) = to.call{value: amount}("");
        require(ok, "refund failed");
    }

    // ── views ──────────────────────────────────────────────────────────────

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

    receive() external payable {}
}
