// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {PERC20PrivatePool, PrivateTransferCore} from "../src/PERC20PrivateTransfer.sol";
import {Grumpkin} from "../src/PERC20OperationAdapter.sol";
import {PoolVm} from "./PERC20PrivateTransfer.t.sol";

contract PERC20PoolSizeTest {
    using Grumpkin for Grumpkin.Point;
    PoolVm private constant VM = PoolVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    PERC20PrivatePool private constant POOL = PERC20PrivatePool(address(0x1234));
    uint256[16] private sk = [uint256(7), 17, 23, 29, 37, 41, 43, 47, 53, 59, 61, 67, 71, 73, 79, 83];

    function _dir(uint256 n) private pure returns (string memory) {
        if (n == 4) return "solidity/fixtures/private_transfer/";
        return n == 8 ? "solidity/fixtures/private_transfer/n8/" : "solidity/fixtures/private_transfer/n16/";
    }

    function _fixture(uint256 n, string memory name) private view returns (bytes memory proof, bytes32[] memory x) {
        string memory path = string.concat(_dir(n), name);
        proof = VM.readFileBinary(string.concat(path, "/proof"));
        bytes memory data = VM.readFileBinary(string.concat(path, "/public_inputs"));
        require(data.length == (3 + 18 * n) * 32);
        x = new bytes32[](3 + 18 * n);
        for (uint256 i; i < x.length; ++i) {
            bytes32 word;
            assembly { word := mload(add(add(data, 32), mul(i, 32))) }
            x[i] = word;
        }
    }

    function _install(uint256 n) private {
        VM.chainId(31337);
        bytes memory code = VM.readFileBinary(string.concat(_dir(n), "verifier.bin"));
        address verifier;
        assembly { verifier := create(0, add(code, 32), mload(code)) }
        PERC20PrivatePool source = new PERC20PrivatePool(verifier, n);
        VM.etch(address(POOL), address(source).code);
        (, bytes32[] memory x) = _fixture(n, "first");
        bytes32[] memory genesis = new bytes32[](10 * n);
        for (uint256 i; i < genesis.length; ++i) {
            genesis[i] = x[2 + i];
        }
        POOL.initialize(genesis);
        require(POOL.members() == n && POOL.INPUT_COUNT() == x.length);
    }

    function _submit(uint256 n, string memory name, bytes32 anchor) private returns (bytes32 tag) {
        (bytes memory proof, bytes32[] memory x) = _fixture(n, name);
        tag = x[2 + 10 * n];
        VM.recordLogs();
        VM.record();
        VM.prank(address(0x8888));
        require(POOL.settle(anchor, proof, x));
        (, bytes32[] memory writes) = VM.accesses(address(POOL));
        PoolVm.Log[] memory logs = VM.getRecordedLogs();
        require(logs.length == 1 && logs[0].topics.length == 2 && logs[0].data.length == 32);
        require(logs[0].topics[0] == keccak256("Settled(bytes32,bytes32)") && logs[0].topics[1] == tag);
        require(abi.decode(logs[0].data, (bytes32)) == POOL.checkpoint(tag));
        require(writes.length == 8 * n + 1);
        uint256 base = uint256(keccak256(abi.encode(uint256(0))));
        for (uint256 i; i < 8 * n; ++i) {
            require(writes[i] == bytes32(base + 2 * n + i));
        }
        require(writes[8 * n] == keccak256(abi.encode(tag, uint256(1))));
        bytes32[] memory state = new bytes32[](10 * n);
        for (uint256 i; i < state.length; ++i) {
            state[i] = POOL.live(i);
        }
        require(POOL.checkpoint(tag) == keccak256(abi.encodePacked(state)));
    }

    function _point(uint256 i) private view returns (Grumpkin.Point memory) {
        return Grumpkin.Point(uint256(POOL.live(i)), uint256(POOL.live(i + 1)));
    }

    function _mul(Grumpkin.Point memory a, uint256 n) private view returns (Grumpkin.Point memory r) {
        while (n != 0) {
            if (n & 1 == 1) r = r.add(a);
            a = a.add(a);
            n >>= 1;
        }
    }

    function _roundTrip(uint256 n) private {
        _install(n);
        bytes32 beforeTag = _submit(n, "tail", 0);
        _submit(n, "back", beforeTag);
        for (uint256 i; i < n; ++i) {
            uint256 expected = i < 2 ? 100 : (i == n - 1 ? 9 : (i == n - 2 ? 1 : 5));
            for (uint256 j; j < 2; ++j) {
                uint256 start = 2 * n + 8 * i + 4 * j;
                Grumpkin.Point memory opened = _point(start + 2).add(_mul(_point(start), sk[i]).negate());
                uint256 amount = j == 0 ? expected : (i >= n - 2 ? 1 : 0);
                require(_mul(opened, sk[i]).equal(_mul(_point(2 * i), amount)), "unexpected balance or counter");
            }
        }
    }

    function _sameShape(uint256 n) private {
        _install(n);
        uint256 snapshot = VM.snapshotState();
        bytes32 first = _submit(n, "first", 0);
        require(VM.revertToState(snapshot));
        snapshot = VM.snapshotState();
        require(_submit(n, "other_payer", 0) != first);
        require(VM.revertToState(snapshot));
        require(_submit(n, "other_payee", 0) == first);
    }

    function testEightRoleChanges() public {
        _sameShape(8);
    }

    function testSixteenRoleChanges() public {
        _sameShape(16);
    }

    function testFour() public {
        _roundTrip(4);
    }

    function testEight() public {
        _roundTrip(8);
    }

    function testSixteen() public {
        _roundTrip(16);
    }

    function testDimensionsAndKeyBinding() public {
        _install(8);
        address verifier = address(POOL.verifier());
        VM.expectRevert(PrivateTransferCore.BadContext.selector);
        new PERC20PrivatePool(verifier, 5);
        (bytes memory proof, bytes32[] memory x) = _fixture(16, "first");
        VM.expectRevert(PrivateTransferCore.BadContext.selector);
        POOL.settle(0, proof, x);
        (proof, x) = _fixture(8, "first");
        x[17] = x[3];
        VM.expectRevert(PrivateTransferCore.UnknownSnapshot.selector);
        POOL.settle(0, proof, x);
    }

    function testLastCounterBoundToProof() public {
        _install(16);
        (bytes memory proof, bytes32[] memory x) = _fixture(16, "tail");
        x[x.length - 1] = x[x.length - 9];
        VM.expectRevert(PrivateTransferCore.BadProof.selector);
        POOL.settle(0, proof, x);
        _submit(16, "tail", 0);
        (proof, x) = _fixture(16, "tail");
        VM.expectRevert(PrivateTransferCore.TagUsed.selector);
        POOL.settle(0, proof, x);
    }
}
