// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Grumpkin} from "../src/PERC20OperationAdapter.sol";
import {PERC20PrivateTransfer, PrivateTransferCore} from "../src/PERC20PrivateTransfer.sol";

interface PoolVm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function accesses(address) external returns (bytes32[] memory, bytes32[] memory);
    function chainId(uint256) external;
    function etch(address, bytes calldata) external;
    function expectRevert(bytes4) external;
    function getRecordedLogs() external returns (Log[] memory);
    function prank(address) external;
    function readFileBinary(string calldata) external view returns (bytes memory);
    function record() external;
    function recordLogs() external;
    function revertToState(uint256) external returns (bool);
    function snapshotState() external returns (uint256);
    function toString(uint256) external pure returns (string memory);
}

contract PERC20PrivateTransferTest {
    using Grumpkin for Grumpkin.Point;
    PoolVm private constant VM = PoolVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    string private constant FIXTURES = "solidity/fixtures/private_transfer/";
    PERC20PrivateTransfer private constant POOL = PERC20PrivateTransfer(address(0x1234));
    address private constant RELAY = address(0x8888);
    uint256[4] private secrets = [uint256(7), 17, 23, 29];

    function setUp() public {
        VM.chainId(31337);
        bytes memory code = VM.readFileBinary(string.concat(FIXTURES, "verifier.bin"));
        address verifier;
        assembly { verifier := create(0, add(code, 32), mload(code)) }
        PERC20PrivateTransfer template = new PERC20PrivateTransfer(verifier);
        VM.etch(address(POOL), address(template).code);
        POOL.initialize(_genesis());
    }

    function _fixture(string memory name) private view returns (bytes memory proof, bytes32[] memory inputs) {
        proof = VM.readFileBinary(string.concat(FIXTURES, name, "/proof"));
        bytes memory raw = VM.readFileBinary(string.concat(FIXTURES, name, "/public_inputs"));
        require(raw.length == 75 * 32);
        inputs = new bytes32[](75);
        for (uint256 i; i < 75; ++i) {
            bytes32 w;
            assembly { w := mload(add(add(raw, 32), mul(i, 32))) }
            inputs[i] = w;
        }
    }

    function _genesis() private view returns (bytes32[40] memory words) {
        (, bytes32[] memory inputs) = _fixture("first");
        for (uint256 i; i < 40; ++i) {
            words[i] = inputs[2 + i];
        }
    }

    function _send(string memory name, bytes32 anchor) private returns (bytes32) {
        (bytes memory proof, bytes32[] memory inputs) = _fixture(name);
        VM.prank(RELAY);
        require(POOL.settle(anchor, proof, inputs));
        require(POOL.checkpoint(inputs[42]) != 0);
        return inputs[42];
    }

    function _point(uint256 i) private view returns (Grumpkin.Point memory) {
        return Grumpkin.Point(uint256(POOL.live(i)), uint256(POOL.live(i + 1)));
    }

    function _times(Grumpkin.Point memory p, uint256 n) private view returns (Grumpkin.Point memory result) {
        while (n != 0) {
            if (n & 1 == 1) result = result.add(p);
            p = p.add(p);
            n >>= 1;
        }
    }

    function _check(uint256[4] memory amounts, uint256[4] memory versions) private view {
        for (uint256 i; i < 4; ++i) {
            uint256 offset = 8 + 8 * i;
            for (uint256 j; j < 2; ++j) {
                uint256 start = offset + j * 4;
                Grumpkin.Point memory r = _point(start);
                require(!r.isIdentity(), "unrandomized fixture");
                Grumpkin.Point memory opened = _point(start + 2).add(_times(r, secrets[i]).negate());
                // Compare sk * plaintext-point with expected * public key.
                require(
                    _times(opened, secrets[i]).equal(_times(_point(2 * i), j == 0 ? amounts[i] : versions[i])),
                    "wrong account balance or spend version"
                );
            }
        }
    }

    function testRecipientCanSpendNewMoneyOnNextCall() public {
        bytes32 first = _send("first", 0);
        _check([uint256(60), 100, 45, 5], [uint256(1), 0, 0, 0]);
        _send("forward", first);
        _check([uint256(60), 100, 20, 30], [uint256(1), 0, 1, 0]);
    }

    function testSameSenderCanPayAgainInOneBlock() public {
        bytes32 first = _send("first", 0);
        bytes32 second = _send("again", first);
        require(second != first);
        _check([uint256(5), 155, 45, 5], [uint256(2), 0, 0, 0]);
    }

    function testOldProofSurvivesIncomingCredit() public {
        _send("credit", 0);
        _send("first", 0);
        _check([uint256(70), 90, 45, 5], [uint256(1), 1, 0, 0]);
    }

    function testDifferentPayersShareAnchorInEitherOrder() public {
        uint256 initial = VM.snapshotState();
        _send("other_payer", 0);
        _send("first", 0);
        _check([uint256(60), 60, 85, 5], [uint256(1), 1, 0, 0]);
        bytes32[40] memory words;
        for (uint256 i; i < 40; ++i) {
            words[i] = POOL.live(i);
        }
        require(VM.revertToState(initial));
        _send("first", 0);
        _send("other_payer", 0);
        for (uint256 i; i < 40; ++i) {
            require(words[i] == POOL.live(i), "order changed live state");
        }
    }

    function _rejectUsed(string memory name, bytes32 anchor, bytes32 tag) private {
        (bytes memory proof, bytes32[] memory inputs) = _fixture(name);
        require(inputs[42] == tag);
        VM.expectRevert(PrivateTransferCore.TagUsed.selector);
        POOL.settle(anchor, proof, inputs);
    }

    function testDifferentSnapshotsOfSameVersionConflictInEitherOrder() public {
        bytes32 credit = _send("credit", 0);
        uint256 initial = VM.snapshotState();
        _rejectUsed("first", 0, _send("all_funds", credit));
        require(VM.revertToState(initial));
        _rejectUsed("all_funds", credit, _send("first", 0));
    }

    function testEightCoverUpdatesPreserveProofAndCannotRenewAuthorization() public {
        bytes32 anchor;
        for (uint256 i = 1; i <= 8; ++i) {
            anchor = _send(string.concat("cover", VM.toString(i)), anchor);
        }
        uint256 initial = VM.snapshotState();
        _rejectUsed("first", 0, _send("later_conflict", anchor));
        require(VM.revertToState(initial));
        _rejectUsed("later_conflict", anchor, _send("first", 0));
        _check([uint256(60), 92, 45, 13], [uint256(1), 8, 0, 0]);
    }

    function testReplayAndCompetingDebitFail() public {
        bytes32 tag = _send("first", 0);
        _rejectUsed("first", 0, tag);
        _rejectUsed("conflict", 0, tag);
    }

    function testRejectsFakeAnchorAndMismatchedState() public {
        (bytes memory proof, bytes32[] memory inputs) = _fixture("forward");
        VM.expectRevert(PrivateTransferCore.UnknownSnapshot.selector);
        POOL.settle(0, proof, inputs);
        bytes32 first = _send("first", 0);
        inputs[14] = 0;
        VM.expectRevert(PrivateTransferCore.UnknownSnapshot.selector);
        POOL.settle(first, proof, inputs);
    }

    function testRejectsAlteredTagOrVersionDelta() public {
        (bytes memory proof, bytes32[] memory inputs) = _fixture("first");
        bytes32 tag = inputs[42];
        inputs[42] = bytes32(uint256(tag) + 1);
        VM.expectRevert(PrivateTransferCore.BadProof.selector);
        POOL.settle(0, proof, inputs);
        inputs[42] = bytes32(uint256(tag) + Grumpkin.FIELD_MODULUS);
        VM.expectRevert(PrivateTransferCore.NonCanonicalInput.selector);
        POOL.settle(0, proof, inputs);
        inputs[42] = tag;
        inputs[47] = inputs[55];
        VM.expectRevert(PrivateTransferCore.BadProof.selector);
        POOL.settle(0, proof, inputs);
        require(POOL.checkpoint(tag) == 0);
    }

    function testRejectsChainAndInstanceChanges() public {
        (bytes memory proof, bytes32[] memory inputs) = _fixture("first");
        VM.chainId(31338);
        VM.expectRevert(PrivateTransferCore.BadContext.selector);
        POOL.settle(0, proof, inputs);
        VM.chainId(31337);
        inputs[1] = bytes32(uint256(0x1235));
        VM.expectRevert(PrivateTransferCore.BadContext.selector);
        POOL.settle(0, proof, inputs);
    }

    function testTrustedBootstrapRestrictions() public {
        bytes32[40] memory words = _genesis();
        VM.expectRevert(PrivateTransferCore.BadGenesis.selector);
        POOL.initialize(words);
        PERC20PrivateTransfer blank = new PERC20PrivateTransfer(address(POOL.verifier()));
        VM.prank(RELAY);
        VM.expectRevert(PrivateTransferCore.BadGenesis.selector);
        blank.initialize(words);
        words[12] = words[0];
        VM.expectRevert(PrivateTransferCore.BadGenesis.selector);
        blank.initialize(words);
        words[12] = 0;
        words[2] = words[0];
        words[3] = words[1];
        VM.expectRevert(PrivateTransferCore.BadGenesis.selector);
        blank.initialize(words);
    }

    function _footprint(string memory name) private returns (bytes32 tag, uint256 size) {
        (bytes memory proof, bytes32[] memory inputs) = _fixture(name);
        size = abi.encodeCall(POOL.settle, (bytes32(0), proof, inputs)).length;
        tag = inputs[42];
        VM.recordLogs();
        VM.record();
        VM.prank(RELAY);
        require(POOL.settle(0, proof, inputs));
        (, bytes32[] memory writes) = VM.accesses(address(POOL));
        PoolVm.Log[] memory logs = VM.getRecordedLogs();
        require(logs.length == 1 && logs[0].topics.length == 2 && logs[0].data.length == 32);
        require(logs[0].topics[0] == keccak256("Settled(bytes32,bytes32)") && logs[0].topics[1] == tag);
        require(abi.decode(logs[0].data, (bytes32)) == POOL.checkpoint(tag));
        // The only variable write location is the publicly tagged checkpoint.
        require(writes.length == 33);
        for (uint256 i; i < 32; ++i) {
            require(writes[i] == bytes32(uint256(keccak256(abi.encode(uint256(0)))) + 8 + i));
        }
        require(writes[32] == keccak256(abi.encode(tag, uint256(1))));
    }

    function testSameAccountWritePatternAcrossRoles() public {
        uint256 initial = VM.snapshotState();
        (bytes32 first, uint256 size) = _footprint("first");
        require(VM.revertToState(initial));
        initial = VM.snapshotState();
        (bytes32 other, uint256 otherSize) = _footprint("other_payer");
        require(first != other && size == otherSize);
        _check([uint256(100), 60, 45, 5], [uint256(0), 1, 0, 0]);
        require(VM.revertToState(initial));
        (bytes32 alt, uint256 altSize) = _footprint("other_payee");
        require(first == alt && size == altSize);
        _check([uint256(60), 100, 5, 45], [uint256(1), 0, 0, 0]);
    }
}
