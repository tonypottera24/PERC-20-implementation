// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {HonkVerifier as TriCipherHonkVerifier} from "../../noir/tricipher/target/evm/TriCipherVerifier.sol";
import {Grumpkin, ITriCipherVerifier, PERC20OperationAdapter} from "../src/PERC20OperationAdapter.sol";

interface OperationVm {
    function chainId(uint256 newChainId) external;
    function etch(address target, bytes calldata code) external;
    function expectRevert(bytes4 revertData) external;
    function prank(address caller) external;
    function readFileBinary(string calldata path) external view returns (bytes memory data);
}

contract AcceptAllVerifier is ITriCipherVerifier {
    function verify(bytes calldata, bytes32[] calldata) external pure returns (bool) {
        return true;
    }
}

contract PERC20OperationAdapterTest {
    OperationVm private constant VM = OperationVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant FIXED_ADAPTER = address(0x1234);
    address private constant SENDER = address(0x1111);
    address private constant RECEIVER = address(0x2222);

    PERC20OperationAdapter private adapter;

    event OperationGas(string operation, uint256 executionGas);

    function setUp() public {
        VM.chainId(31337);
        TriCipherHonkVerifier generatedVerifier = new TriCipherHonkVerifier();

        Grumpkin.Point memory zeroPoint;
        PERC20OperationAdapter.Ciphertext memory zeroCiphertext;
        PERC20OperationAdapter template =
            new PERC20OperationAdapter(address(generatedVerifier), address(0), zeroPoint, zeroCiphertext);
        VM.etch(FIXED_ADAPTER, address(template).code);
        adapter = PERC20OperationAdapter(FIXED_ADAPTER);

        adapter.initializeGenesis(SENDER, _key1(), _boundCiphertext());
        VM.prank(RECEIVER);
        adapter.register(_key2());
    }

    function testTransferWithRealProof() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("transfer");
        PERC20OperationAdapter.Ciphertext memory oldBound = _ciphertext(publicInputs, 18);
        PERC20OperationAdapter.Ciphertext memory receiverAmount = _ciphertext(publicInputs, 14);

        VM.prank(SENDER);
        uint256 gasBefore = gasleft();
        require(adapter.transfer(RECEIVER, proof, publicInputs));
        emit OperationGas("transfer", gasBefore - gasleft());

        (,, PERC20OperationAdapter.Ciphertext memory senderBalance, uint64 senderVersion) = adapter.account(SENDER);
        (,, PERC20OperationAdapter.Ciphertext memory receiverBalance,) = adapter.account(RECEIVER);

        require(adapter.nonces(SENDER) == 1, "sender nonce was not consumed");
        require(senderVersion == 2, "sender history was not reset");
        require(!adapter.isHistoricalBalance(SENDER, oldBound), "spent history remained active");
        require(adapter.isHistoricalBalance(SENDER, senderBalance), "post-balance missing");
        require(adapter.isHistoricalBalance(RECEIVER, receiverBalance), "receive history missing");
        _assertCiphertextEqual(receiverBalance, receiverAmount, "receiver balance mismatch");
    }

    function testApproveWithRealProof() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("approve");
        PERC20OperationAdapter.Ciphertext memory ownerAmount = _ciphertext(publicInputs, 10);
        PERC20OperationAdapter.Ciphertext memory receiverAmount = _ciphertext(publicInputs, 14);
        PERC20OperationAdapter.Ciphertext memory oldBound = _ciphertext(publicInputs, 18);

        VM.prank(SENDER);
        uint256 gasBefore = gasleft();
        require(adapter.approve(RECEIVER, proof, publicInputs));
        emit OperationGas("approve", gasBefore - gasleft());

        (
            PERC20OperationAdapter.Ciphertext memory storedOwnerView,
            PERC20OperationAdapter.Ciphertext memory storedReceiverView
        ) = adapter.allowance(SENDER, RECEIVER);
        (,, PERC20OperationAdapter.Ciphertext memory ownerBalance, uint64 ownerVersion) = adapter.account(SENDER);

        require(adapter.nonces(SENDER) == 1, "owner nonce was not consumed");
        require(ownerVersion == 2, "approve did not reset owner history");
        require(!adapter.isHistoricalBalance(SENDER, oldBound), "old owner bound remained active");
        require(adapter.isHistoricalBalance(SENDER, ownerBalance), "new owner bound missing");
        _assertCiphertextEqual(storedOwnerView, ownerAmount, "owner allowance mismatch");
        _assertCiphertextEqual(storedReceiverView, receiverAmount, "receiver allowance mismatch");
    }

    function testApproveThenTransferFromWithRealProof() public {
        (bytes memory approveProof, bytes32[] memory approveInputs) = _fixture("approve");
        VM.prank(SENDER);
        require(adapter.approve(RECEIVER, approveProof, approveInputs));

        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("transfer_from");
        PERC20OperationAdapter.Ciphertext memory receiverAmount = _ciphertext(publicInputs, 10);

        VM.prank(RECEIVER);
        uint256 gasBefore = gasleft();
        require(adapter.transferFrom(SENDER, proof, publicInputs));
        emit OperationGas("transferFrom", gasBefore - gasleft());

        (PERC20OperationAdapter.Ciphertext memory ownerView, PERC20OperationAdapter.Ciphertext memory receiverView) =
            adapter.allowance(SENDER, RECEIVER);
        (,, PERC20OperationAdapter.Ciphertext memory receiverBalance,) = adapter.account(RECEIVER);

        require(adapter.nonces(SENDER) == 1, "approve nonce mismatch");
        require(adapter.nonces(RECEIVER) == 1, "receiver nonce was not consumed");
        _assertIdentity(ownerView, "owner allowance did not reach zero");
        _assertIdentity(receiverView, "receiver allowance did not reach zero");
        _assertCiphertextEqual(receiverBalance, receiverAmount, "withdrawal was not received");
        require(adapter.isHistoricalBalance(RECEIVER, receiverBalance), "withdrawal history missing");
    }

    function testRejectsReplayByNonce() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("transfer");
        VM.prank(SENDER);
        require(adapter.transfer(RECEIVER, proof, publicInputs));

        VM.expectRevert(PERC20OperationAdapter.ContextNonceMismatch.selector);
        VM.prank(SENDER);
        adapter.transfer(RECEIVER, proof, publicInputs);
    }

    function testRejectsStaleBalanceEvenWithNextNonce() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("transfer");
        VM.prank(SENDER);
        require(adapter.transfer(RECEIVER, proof, publicInputs));
        publicInputs[5] = bytes32(uint256(1));

        VM.expectRevert(PERC20OperationAdapter.BoundNotAdmissible.selector);
        VM.prank(SENDER);
        adapter.transfer(RECEIVER, proof, publicInputs);
    }

    function testRejectsStaleAllowanceEvenWithNextNonce() public {
        (bytes memory approveProof, bytes32[] memory approveInputs) = _fixture("approve");
        VM.prank(SENDER);
        require(adapter.approve(RECEIVER, approveProof, approveInputs));

        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("transfer_from");
        VM.prank(RECEIVER);
        require(adapter.transferFrom(SENDER, proof, publicInputs));
        publicInputs[5] = bytes32(uint256(1));

        VM.expectRevert(PERC20OperationAdapter.AllowanceBoundMismatch.selector);
        VM.prank(RECEIVER);
        adapter.transferFrom(SENDER, proof, publicInputs);
    }

    function testRejectsOperationCrossUse() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("approve");

        VM.expectRevert(PERC20OperationAdapter.ContextOperationMismatch.selector);
        VM.prank(SENDER);
        adapter.transfer(RECEIVER, proof, publicInputs);
    }

    function testRejectsCrossDeploymentContext() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("transfer");
        publicInputs[1] = bytes32(uint256(uint160(address(0x5678))));

        VM.expectRevert(PERC20OperationAdapter.ContextContractMismatch.selector);
        VM.prank(SENDER);
        adapter.transfer(RECEIVER, proof, publicInputs);
    }

    function testRejectsCrossSenderContext() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("transfer");

        VM.expectRevert(PERC20OperationAdapter.ContextSenderMismatch.selector);
        VM.prank(RECEIVER);
        adapter.transfer(SENDER, proof, publicInputs);
    }

    function testRejectsTamperedProofAtOperationBoundary() public {
        (bytes memory proof, bytes32[] memory publicInputs) = _fixture("transfer");
        proof[0] = bytes1(uint8(proof[0]) ^ 1);

        VM.expectRevert(PERC20OperationAdapter.InvalidProof.selector);
        VM.prank(SENDER);
        adapter.transfer(RECEIVER, proof, publicInputs);
    }

    function testApproveOverwriteRestoresPreviousOwnerView() public {
        AcceptAllVerifier mockVerifier = new AcceptAllVerifier();
        PERC20OperationAdapter mockAdapter =
            new PERC20OperationAdapter(address(mockVerifier), SENDER, _key1(), _boundCiphertext());
        VM.prank(RECEIVER);
        mockAdapter.register(_key2());

        (, bytes32[] memory publicInputs) = _fixture("approve");
        publicInputs[1] = bytes32(uint256(uint160(address(mockAdapter))));
        VM.prank(SENDER);
        require(mockAdapter.approve(RECEIVER, "", publicInputs));

        (,, PERC20OperationAdapter.Ciphertext memory balanceAfterFirst,) = mockAdapter.account(SENDER);
        publicInputs[5] = bytes32(uint256(1));
        _writeCiphertext(publicInputs, 18, balanceAfterFirst);
        VM.prank(SENDER);
        require(mockAdapter.approve(RECEIVER, "", publicInputs));

        (,, PERC20OperationAdapter.Ciphertext memory balanceAfterSecond, uint64 version) = mockAdapter.account(SENDER);
        require(version == 3, "overwrite did not reset history");
        _assertCiphertextEqual(
            balanceAfterSecond, balanceAfterFirst, "previous allowance was not restored before overwrite"
        );
    }

    function _fixture(string memory operation)
        private
        view
        returns (bytes memory proof, bytes32[] memory publicInputs)
    {
        string memory root = string.concat("solidity/fixtures/", operation, "/");
        proof = VM.readFileBinary(string.concat(root, "proof"));
        bytes memory encodedInputs = VM.readFileBinary(string.concat(root, "public_inputs"));
        require(encodedInputs.length == 22 * 32, "unexpected public-input fixture length");

        publicInputs = new bytes32[](22);
        for (uint256 i = 0; i < publicInputs.length; ++i) {
            bytes32 value;
            assembly {
                value := mload(add(add(encodedInputs, 0x20), mul(i, 0x20)))
            }
            publicInputs[i] = value;
        }
    }

    function _key1() private pure returns (Grumpkin.Point memory) {
        return Grumpkin.Point({
            x: 0x0e602b9dd6a3e8d039a17f069add3f9c2a187a8f629a1de60a33a8067b9b2842,
            y: 0x14cc8e83df1b5cbb163bd2c94005cb0707fe570def5a165242b1c1419cb014cb
        });
    }

    function _key2() private pure returns (Grumpkin.Point memory) {
        return Grumpkin.Point({
            x: 0x0e87adeb447dd2a5c34d77b6af4648f7357151a8f5683fc62f950761ff19f2ad,
            y: 0x2e4b8be963c19942c29c22a922bef82b414e0454cab4cda2b8365b8676e8cd61
        });
    }

    function _boundCiphertext() private pure returns (PERC20OperationAdapter.Ciphertext memory) {
        return PERC20OperationAdapter.Ciphertext({
            r: Grumpkin.Point({
                x: 0x17e6386beac25fd11573fe37404e61d754a91ee7722dbd0c1c7fff157ed56573,
                y: 0x2be1ab9ccce96a8deeb82e85a35cc26804269db7ea57bc0e0afa3b835dfcff73
            }),
            s: Grumpkin.Point({
                x: 0x13bc065d9a3ea6c5a58df8b3f5558710a5dac0697dfd0902e67aa7647c8a3c79,
                y: 0x1c119b74349ee25a95c15dd157fa2636fb3c7d81ab73dd0a964dd3d9f639d7a7
            })
        });
    }

    function _ciphertext(bytes32[] memory publicInputs, uint256 offset)
        private
        pure
        returns (PERC20OperationAdapter.Ciphertext memory)
    {
        return PERC20OperationAdapter.Ciphertext({
            r: Grumpkin.Point({x: uint256(publicInputs[offset]), y: uint256(publicInputs[offset + 1])}),
            s: Grumpkin.Point({x: uint256(publicInputs[offset + 2]), y: uint256(publicInputs[offset + 3])})
        });
    }

    function _writeCiphertext(
        bytes32[] memory publicInputs,
        uint256 offset,
        PERC20OperationAdapter.Ciphertext memory ciphertext
    ) private pure {
        publicInputs[offset] = bytes32(ciphertext.r.x);
        publicInputs[offset + 1] = bytes32(ciphertext.r.y);
        publicInputs[offset + 2] = bytes32(ciphertext.s.x);
        publicInputs[offset + 3] = bytes32(ciphertext.s.y);
    }

    function _assertCiphertextEqual(
        PERC20OperationAdapter.Ciphertext memory actual,
        PERC20OperationAdapter.Ciphertext memory expected,
        string memory message
    ) private pure {
        require(
            actual.r.x == expected.r.x && actual.r.y == expected.r.y && actual.s.x == expected.s.x
                && actual.s.y == expected.s.y,
            message
        );
    }

    function _assertIdentity(PERC20OperationAdapter.Ciphertext memory ciphertext, string memory message) private pure {
        require(ciphertext.r.x == 0 && ciphertext.r.y == 0 && ciphertext.s.x == 0 && ciphertext.s.y == 0, message);
    }
}
