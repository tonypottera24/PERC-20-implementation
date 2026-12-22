// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Grumpkin, PERC20OperationAdapter} from "../src/PERC20OperationAdapter.sol";
import {PERC20PrivateRecipientAdapter} from "../src/PERC20PrivateRecipientAdapter.sol";

interface RecipientVm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function accesses(address target) external returns (bytes32[] memory readSlots, bytes32[] memory writeSlots);
    function chainId(uint256 chainId) external;
    function etch(address target, bytes calldata code) external;
    function expectRevert(bytes4 selector) external;
    function getRecordedLogs() external returns (Log[] memory);
    function prank(address sender) external;
    function readFileBinary(string calldata path) external view returns (bytes memory);
    function record() external;
    function recordLogs() external;
    function revertToState(uint256 id) external returns (bool);
    function snapshotState() external returns (uint256);
}

contract PERC20PrivateRecipientTest {
    using Grumpkin for Grumpkin.Point;

    RecipientVm private constant VM = RecipientVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant FIXED_ADAPTER = address(0x1234);
    address private constant SENDER = address(0x1111);
    string private constant FIXTURES = "solidity/fixtures/private_recipient/";

    address[4] private candidates = [address(0x2222), address(0x3333), address(0x4444), address(0x5555)];
    uint256[4] private secrets = [uint256(17), uint256(23), uint256(29), uint256(31)];
    PERC20PrivateRecipientAdapter private adapter;

    event RecipientExecutionGas(string scenario, uint256 gasUsed);

    function setUp() public {
        VM.chainId(31337);
        address transferVerifier = _deployVerifier("transfer_verifier.bin");
        address recipientVerifier = _deployVerifier("recipient_verifier.bin");
        PERC20PrivateRecipientAdapter template =
            new PERC20PrivateRecipientAdapter(transferVerifier, recipientVerifier, 4);
        VM.etch(FIXED_ADAPTER, address(template).code);
        adapter = PERC20PrivateRecipientAdapter(FIXED_ADAPTER);

        (, bytes32[] memory inputs) = _fixture("first");
        adapter.initializeGenesis(SENDER, _point(inputs, 5), _ciphertext(inputs, 11));
        for (uint256 i = 0; i < candidates.length; i++) {
            VM.prank(candidates[i]);
            adapter.register(_point(inputs, 19 + 2 * i));
        }
    }

    function testFirstCandidateReceivesFullCredit() public {
        _checkWorld("first", 0);
    }

    function testLastCandidateReceivesFullCredit() public {
        _checkWorld("last", 3);
    }

    function testRecipientChoiceUsesSameLogsAndStorageWriteLocations() public {
        uint256 initial = VM.snapshotState();
        (bytes32 logsFirst, bytes32 slotsFirst, uint256 calldataFirst) = _publicFootprint("first");
        require(VM.revertToState(initial), "could not restore initial state");
        (bytes32 logsLast, bytes32 slotsLast, uint256 calldataLast) = _publicFootprint("last");
        require(logsFirst == logsLast, "recipient choice affected event");
        require(slotsFirst == slotsLast, "recipient choice affected write locations");
        require(calldataFirst == calldataLast, "recipient choice affected calldata length");
    }

    function testRecipientCanSpendFromNewBalanceOnNextCall() public {
        (bytes memory proof, bytes32[] memory inputs) = _fixture("first");
        VM.prank(SENDER);
        require(adapter.transferPrivateRecipient(proof, inputs));

        (bytes memory forwardProof, bytes32[] memory forwardInputs) = _fixture("forward");
        Grumpkin.Point memory oldBalance = _open(_balance(candidates[0]), secrets[0]);
        Grumpkin.Point memory debit = _open(_ciphertext(forwardInputs, 7), secrets[0]);
        VM.prank(candidates[0]);
        require(adapter.transferPrivateRecipient(forwardProof, forwardInputs));
        require(_open(_balance(candidates[0]), secrets[0]).equal(oldBalance.add(debit.negate())), "wrong remainder");
        require(adapter.nonces(candidates[0]) == 1, "spender nonce not consumed");
    }

    function testRejectsChangedCredit() public {
        (bytes memory proof, bytes32[] memory inputs) = _fixture("first");
        (, bytes32[] memory otherInputs) = _fixture("last");
        for (uint256 i = 0; i < 4; i++) {
            inputs[27 + i] = otherInputs[27 + i];
        }
        VM.expectRevert(PERC20OperationAdapter.InvalidProof.selector);
        VM.prank(SENDER);
        adapter.transferPrivateRecipient(proof, inputs);
    }

    function testRejectsDuplicateCandidate() public {
        (bytes memory proof, bytes32[] memory inputs) = _fixture("first");
        inputs[16] = inputs[15];
        VM.expectRevert(PERC20PrivateRecipientAdapter.InvalidCandidateSet.selector);
        VM.prank(SENDER);
        adapter.transferPrivateRecipient(proof, inputs);
    }

    function testRejectsDuplicateCandidateKeyUnderDifferentAddresses() public {
        (bytes memory proof, bytes32[] memory inputs) = _fixture("first");
        address aliasAccount = address(0x3334);
        VM.prank(aliasAccount);
        adapter.register(_point(inputs, 19));
        inputs[16] = bytes32(uint256(uint160(aliasAccount)));
        inputs[21] = inputs[19];
        inputs[22] = inputs[20];
        VM.expectRevert(PERC20PrivateRecipientAdapter.DuplicateEncryptionKey.selector);
        VM.prank(SENDER);
        adapter.transferPrivateRecipient(proof, inputs);
    }

    function testRejectsReplay() public {
        (bytes memory proof, bytes32[] memory inputs) = _fixture("first");
        VM.prank(SENDER);
        require(adapter.transferPrivateRecipient(proof, inputs));
        VM.expectRevert(PERC20OperationAdapter.ContextNonceMismatch.selector);
        VM.prank(SENDER);
        adapter.transferPrivateRecipient(proof, inputs);
    }

    function _checkWorld(string memory name, uint256 recipient) private {
        (bytes memory proof, bytes32[] memory inputs) = _fixture(name);
        VM.prank(SENDER);
        uint256 gasBefore = gasleft();
        require(adapter.transferPrivateRecipient(proof, inputs));
        emit RecipientExecutionGas(name, gasBefore - gasleft());

        Grumpkin.Point memory amount = _open(_ciphertext(inputs, 7), 7);
        require(!amount.isIdentity(), "fixture has zero payment");
        Grumpkin.Point memory oldBalance = _open(_ciphertext(inputs, 11), 7);
        require(_open(_balance(SENDER), 7).equal(oldBalance.add(amount.negate())), "wrong sender debit");
        require(adapter.nonces(SENDER) == 1, "sender nonce not consumed");
        for (uint256 i = 0; i < candidates.length; i++) {
            PERC20OperationAdapter.Ciphertext memory balance = _balance(candidates[i]);
            require(!balance.r.isIdentity(), "a candidate balance was not rerandomized");
            Grumpkin.Point memory expected = i == recipient ? amount : Grumpkin.identity();
            require(_open(balance, secrets[i]).equal(expected), "wrong candidate plaintext");
            (uint64 earliest, uint64 latest) = adapter.snapshotRange(candidates[i]);
            require(earliest == 0 && latest == 1, "candidate snapshot did not advance");
            require(adapter.nonces(candidates[i]) == 0, "candidate nonce changed");
        }
    }

    function _publicFootprint(string memory name)
        private
        returns (bytes32 eventHash, bytes32 writesHash, uint256 calldataLength)
    {
        (bytes memory proof, bytes32[] memory inputs) = _fixture(name);
        calldataLength = abi.encodeCall(adapter.transferPrivateRecipient, (proof, inputs)).length;
        VM.recordLogs();
        VM.record();
        VM.prank(SENDER);
        require(adapter.transferPrivateRecipient(proof, inputs));
        RecipientVm.Log[] memory logs = VM.getRecordedLogs();
        (, bytes32[] memory writes) = VM.accesses(address(adapter));
        require(logs.length == 1 && logs[0].emitter == address(adapter), "unexpected recipient-dependent log");
        require(writes.length >= 5, "did not capture account writes");
        eventHash = keccak256(abi.encode(logs[0].topics, logs[0].data));
        writesHash = keccak256(abi.encode(writes));
    }

    function _deployVerifier(string memory name) private returns (address deployed) {
        bytes memory code = VM.readFileBinary(string.concat(FIXTURES, name));
        assembly {
            deployed := create(0, add(code, 0x20), mload(code))
        }
        require(deployed.code.length != 0, "verifier deployment failed");
    }

    function _fixture(string memory name) private view returns (bytes memory proof, bytes32[] memory inputs) {
        proof = VM.readFileBinary(string.concat(FIXTURES, name, "/proof"));
        bytes memory words = VM.readFileBinary(string.concat(FIXTURES, name, "/public_inputs"));
        require(words.length == 43 * 32, "wrong public input length");
        inputs = new bytes32[](43);
        for (uint256 i = 0; i < inputs.length; i++) {
            bytes32 word;
            assembly {
                word := mload(add(add(words, 0x20), mul(i, 0x20)))
            }
            inputs[i] = word;
        }
    }

    function _balance(address owner) private view returns (PERC20OperationAdapter.Ciphertext memory balance) {
        (,, balance,) = adapter.account(owner);
    }

    function _point(bytes32[] memory inputs, uint256 offset) private pure returns (Grumpkin.Point memory) {
        return Grumpkin.Point(uint256(inputs[offset]), uint256(inputs[offset + 1]));
    }

    function _ciphertext(bytes32[] memory inputs, uint256 offset)
        private
        pure
        returns (PERC20OperationAdapter.Ciphertext memory)
    {
        return PERC20OperationAdapter.Ciphertext(_point(inputs, offset), _point(inputs, offset + 2));
    }

    function _open(PERC20OperationAdapter.Ciphertext memory ciphertext, uint256 secret)
        private
        view
        returns (Grumpkin.Point memory)
    {
        Grumpkin.Point memory shared = Grumpkin.identity();
        Grumpkin.Point memory term = ciphertext.r;
        while (secret > 0) {
            if (secret & 1 == 1) shared = shared.add(term);
            secret >>= 1;
            if (secret > 0) term = term.add(term);
        }
        return ciphertext.s.add(shared.negate());
    }
}
