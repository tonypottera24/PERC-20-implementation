// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {
    HonkVerifier as TriCipherHonkVerifier,
    IVerifier as TriCipherIVerifier
} from "../../noir/tricipher/target/evm/TriCipherVerifier.sol";

interface TriCipherVm {
    function readFileBinary(string calldata path) external view returns (bytes memory data);
}

contract TriCipherVerifierTest {
    TriCipherVm private constant VM = TriCipherVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    string private constant PROOF_PATH = "noir/tricipher/target/evm/proof";
    string private constant PUBLIC_INPUTS_PATH = "noir/tricipher/target/evm/public_inputs";

    TriCipherHonkVerifier private verifier;

    event VerificationGas(uint256 gasUsed);

    function setUp() public {
        verifier = new TriCipherHonkVerifier();
    }

    function testValidFixture() public {
        bytes memory proof = VM.readFileBinary(PROOF_PATH);
        bytes32[] memory publicInputs = _loadPublicInputs();

        uint256 gasBefore = gasleft();
        bool accepted = verifier.verify(proof, publicInputs);
        uint256 verificationGas = gasBefore - gasleft();

        emit VerificationGas(verificationGas);
        require(accepted, "valid fixture was rejected");
    }

    function testRejectsTamperedProof() public view {
        bytes memory proof = VM.readFileBinary(PROOF_PATH);
        bytes32[] memory publicInputs = _loadPublicInputs();
        proof[0] = bytes1(uint8(proof[0]) ^ 1);

        require(!_accepts(proof, publicInputs), "tampered proof was accepted");
    }

    function testRejectsTamperedContext() public view {
        bytes memory proof = VM.readFileBinary(PROOF_PATH);
        bytes32[] memory publicInputs = _loadPublicInputs();
        publicInputs[0] = bytes32(uint256(publicInputs[0]) + 1);

        require(!_accepts(proof, publicInputs), "tampered context was accepted");
    }

    function testRejectsTamperedCiphertext() public view {
        bytes memory proof = VM.readFileBinary(PROOF_PATH);
        bytes32[] memory publicInputs = _loadPublicInputs();
        publicInputs[10] = bytes32(uint256(publicInputs[10]) + 1);

        require(!_accepts(proof, publicInputs), "tampered ciphertext was accepted");
    }

    function _loadPublicInputs() private view returns (bytes32[] memory publicInputs) {
        bytes memory encoded = VM.readFileBinary(PUBLIC_INPUTS_PATH);
        require(encoded.length == 23 * 32, "unexpected public-input length");

        publicInputs = new bytes32[](23);
        for (uint256 i = 0; i < publicInputs.length; ++i) {
            bytes32 value;
            assembly {
                value := mload(add(add(encoded, 0x20), mul(i, 0x20)))
            }
            publicInputs[i] = value;
        }
    }

    function _accepts(bytes memory proof, bytes32[] memory publicInputs) private view returns (bool) {
        (bool succeeded, bytes memory result) =
            address(verifier).staticcall(abi.encodeCall(TriCipherIVerifier.verify, (proof, publicInputs)));
        return succeeded && result.length == 32 && abi.decode(result, (bool));
    }
}

