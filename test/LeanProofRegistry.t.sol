// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IAttestationVerifier} from "../src/IAttestationVerifier.sol";
import {AttestationHub} from "../src/AttestationHub.sol";
import {LeanProofRegistry} from "../src/LeanProofRegistry.sol";
import {IAttestationVerifier} from "../src/IAttestationVerifier.sol";
import {MultiBeacon} from "governance/MultiBeacon.sol";
import {IGovernanceStructure} from "governance/IGovernanceStructure.sol";
import {OwnedStructure} from "governance/structures/OwnedStructure.sol";
import {GovernedProxy} from "governance/GovernedProxy.sol";

/// A verifier that accepts exactly one (batchDigest, attestation) pair.
contract MockVerifier is IAttestationVerifier {
    bool public accept = true;

    function set(bool ok) external {
        accept = ok;
    }

    function verify(bytes32, bytes calldata) external view returns (bool) {
        return accept;
    }
}

/// A data registry stub answering `isAvailable` from a set the test controls.
contract MockRegistry {
    mapping(bytes32 => bool) public available;

    function set(bytes32 id, bool ok) external {
        available[id] = ok;
    }

    function isAvailable(bytes32 id) external view returns (bool) {
        return available[id];
    }
}

/// Builds the post-G-7 hub set: one MultiBeacon (OwnedStructure) with the hub
/// core registered under attest.AttestationHub behind a GovernedProxy.
contract LeanHubSet {
    bytes32 internal constant HUB_ID = keccak256("attest.AttestationHub");
    MultiBeacon public beacon;
    OwnedStructure public structure;
    AttestationHub public hub;

    constructor(address verifier_) {
        structure = new OwnedStructure(address(this));
        beacon = new MultiBeacon(IGovernanceStructure(address(structure)));
        beacon.registerCore(HUB_ID, address(new AttestationHub()), "");
        hub = AttestationHub(address(new GovernedProxy(
            address(beacon), HUB_ID,
            abi.encodeCall(AttestationHub.initialize, (IAttestationVerifier(verifier_), msg.sender))
        )));
    }
}

contract LeanProofRegistryTest is Test {
    receive() external payable {}

    AttestationHub hub;
    MockVerifier verifier;
    MockRegistry registry;
    LeanProofRegistry reg;

    bytes32 constant CHECKER = keccak256("lean-checker-image");
    bytes32 constant STMT = keccak256("theorem: 2 + 2 = 4");
    bytes32 constant EXPORT = keccak256("export-blob");
    bytes32 constant TASK = keccak256("task-1");

    address author = makeAddr("author");
    address funder = makeAddr("funder");

    function setUp() public {
        verifier = new MockVerifier();
        hub = new LeanHubSet(address(verifier)).hub();
        registry = new MockRegistry();
        reg = new LeanProofRegistry(address(hub), CHECKER, address(registry));
        vm.deal(funder, 100 ether);
        vm.deal(address(this), 100 ether);
    }

    function _attest() internal {
        AttestationHub.Statement[] memory s = new AttestationHub.Statement[](1);
        s[0] = AttestationHub.Statement({programId: CHECKER, statementDigest: STMT});
        bytes32 batchDigest = hub.batchDigestOf(s);
        hub.attest(batchDigest, s, hex"00");
    }

    function _open(uint256 escrow) internal returns (bytes32) {
        reg.openTask{value: escrow}(TASK, STMT, author, uint64(block.timestamp + 1000));
        return TASK;
    }

    // ── open ─────────────────────────────────────────────────────────────

    function testOpenTaskPinsTheStatement() public {
        _open(1 ether);
        LeanProofRegistry.Task memory t = reg.taskOf(TASK);
        assertEq(t.statementDigest, STMT);
        assertEq(t.author, author);
        assertEq(t.escrow, 1 ether);
        assertFalse(t.paid);
        assertEq(reg.taskCount(), 1);
    }

    function testOpenRejectsEmptyStatement() public {
        vm.expectRevert(LeanProofRegistry.EmptyStatement.selector);
        reg.openTask(TASK, bytes32(0), author, uint64(block.timestamp + 1000));
    }

    function testOpenRejectsNoEscrow() public {
        vm.expectRevert(LeanProofRegistry.EscrowRequired.selector);
        reg.openTask(TASK, STMT, author, uint64(block.timestamp + 1000));
    }

    function testOpenRejectsDuplicateTask() public {
        _open(1 ether);
        vm.expectRevert(abi.encodeWithSelector(LeanProofRegistry.TaskExists.selector, TASK));
        reg.openTask{value: 1 ether}(TASK, STMT, author, uint64(block.timestamp + 1000));
    }

    // ── claim ────────────────────────────────────────────────────────────

    function testClaimPaysAuthorWhenAttested() public {
        _open(1 ether);
        _attest();
        registry.set(EXPORT, true);

        uint256 before = author.balance;
        reg.claim(TASK, EXPORT);
        assertEq(author.balance, before + 1 ether);
        assertTrue(reg.taskOf(TASK).paid);
        assertEq(address(reg).balance, 0);
    }

    function testClaimRejectedWithoutAttestation() public {
        _open(1 ether);
        registry.set(EXPORT, true);
        vm.expectRevert(abi.encodeWithSelector(LeanProofRegistry.NotAttested.selector, CHECKER, STMT));
        reg.claim(TASK, EXPORT);
    }

    function testClaimRejectedWhenExportUnavailable() public {
        _open(1 ether);
        _attest();
        // registry has no availability for EXPORT
        vm.expectRevert(abi.encodeWithSelector(LeanProofRegistry.ExportUnavailable.selector, EXPORT));
        reg.claim(TASK, EXPORT);
    }

    function testClaimWithoutRegistryNeedsNoExport() public {
        LeanProofRegistry bare = new LeanProofRegistry(address(hub), CHECKER, address(0));
        bare.openTask{value: 1 ether}(TASK, STMT, author, uint64(block.timestamp + 1000));
        _attest();
        uint256 before = author.balance;
        bare.claim(TASK, bytes32(0));
        assertEq(author.balance, before + 1 ether);
    }

    function testClaimCannotBePaidTwice() public {
        _open(1 ether);
        _attest();
        registry.set(EXPORT, true);
        reg.claim(TASK, EXPORT);
        vm.expectRevert(LeanProofRegistry.AlreadySettled.selector);
        reg.claim(TASK, EXPORT);
    }

    function testClaimRejectsUnknownTask() public {
        vm.expectRevert(abi.encodeWithSelector(LeanProofRegistry.UnknownTask.selector, TASK));
        reg.claim(TASK, EXPORT);
    }

    // ── refund ───────────────────────────────────────────────────────────

    function testRefundAfterDeadline() public {
        reg.openTask{value: 1 ether}(TASK, STMT, author, uint64(block.timestamp + 10));
        vm.warp(block.timestamp + 11);
        uint256 before = address(this).balance;
        reg.refund(TASK);
        assertEq(address(this).balance, before + 1 ether);
        assertTrue(reg.taskOf(TASK).refunded);
    }

    function testRefundRejectedBeforeDeadline() public {
        _open(1 ether);
        vm.expectRevert();
        reg.refund(TASK);
    }

    function testRefundRejectedAfterPaid() public {
        _open(1 ether);
        _attest();
        registry.set(EXPORT, true);
        reg.claim(TASK, EXPORT);
        vm.warp(block.timestamp + 2000);
        vm.expectRevert(LeanProofRegistry.AlreadySettled.selector);
        reg.refund(TASK);
    }

    // ── views ────────────────────────────────────────────────────────────

    function testStatementIdIsTheHubKey() public {
        _open(1 ether);
        bytes32 id = reg.statementIdOf(TASK);
        assertEq(id, keccak256(abi.encode(CHECKER, STMT)));
    }
}
