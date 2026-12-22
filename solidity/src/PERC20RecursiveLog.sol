// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Grumpkin, ITriCipherVerifier} from "./PERC20OperationAdapter.sol";

/// @notice Experimental single-proof settlement for the private log.
/// @dev Setup certifies both verifiers, the matching directory and the common stride.
contract PERC20RecursiveLog {
    ITriCipherVerifier public immutable direct;
    ITriCipherVerifier public immutable recursive;
    bytes32 public immutable registry;
    uint256 public immutable stride;
    uint256 public height;
    mapping(uint256 => bytes32) public prefix;
    mapping(bytes32 => bool) public spent;

    error BadContext();
    error BadProof();
    error TagUsed();

    event Appended(
        uint256 indexed position,
        bytes32 tag,
        bytes32 credit,
        uint64 debit,
        bytes32 rx,
        bytes32 ry,
        uint64 notice,
        bytes32 digest
    );

    constructor(address shortVerifier, address longVerifier, bytes32 directory, uint32 bound) {
        if (
            shortVerifier.code.length == 0 || longVerifier.code.length == 0 || shortVerifier == longVerifier
                || directory == 0 || bound == 0
        ) revert BadContext();
        direct = ITriCipherVerifier(shortVerifier);
        recursive = ITriCipherVerifier(longVerifier);
        registry = directory;
        stride = bound;
    }

    // The direct circuit also takes start, prior, before and after. These
    // must all be zero for a single complete proof beginning at genesis.
    function _check(bytes calldata proof, bytes32[] calldata x, uint256 anchor) private view {
        if (anchor > stride) {
            if (!recursive.verify(proof, x)) revert BadProof();
        } else {
            bytes32[] memory statement = new bytes32[](15);
            for (uint256 i; i < 3; ++i) {
                statement[i] = x[i];
            }
            statement[4] = x[3];
            statement[6] = x[4];
            for (uint256 i; i < 6; ++i) {
                statement[9 + i] = x[5 + i];
            }
            if (!direct.verify(proof, statement)) revert BadProof();
        }
    }

    // Public words: chain, contract, directory, reference height and digest,
    // followed by tag, credit, debit, ephemeral point and notice.
    function settle(bytes calldata proof, bytes32[] calldata x) external returns (bool) {
        uint256 head = height;
        if (head >= type(uint64).max || x.length != 11 || proof.length == 0) revert BadContext();
        for (uint256 j; j < 11; ++j) {
            if (uint256(x[j]) >= Grumpkin.FIELD_MODULUS) revert BadContext();
        }
        uint256 anchor = uint256(x[3]);
        if (
            uint256(x[0]) != block.chainid || uint256(x[1]) != uint160(address(this)) || x[2] != registry
                || anchor > head || prefix[anchor] != x[4]
        ) revert BadContext();
        bytes32 tag = x[5];
        if (tag == 0 || spent[tag]) revert TagUsed();
        _check(proof, x, anchor);
        uint64 debit = uint64(uint256(x[7]));
        bytes32 digest = bytes32(uint256(sha256(abi.encodePacked(prefix[head], tag, x[6], debit))) >> 8);
        spent[tag] = true;
        height = head + 1;
        prefix[head + 1] = digest;
        emit Appended(head + 1, tag, x[6], debit, x[8], x[9], uint64(uint256(x[10])), digest);
        return true;
    }
}
