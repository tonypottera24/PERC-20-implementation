// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Grumpkin, ITriCipherVerifier} from "./PERC20OperationAdapter.sol";

/// @notice Segmented log experiment. The initializer certifies the directory, supply
/// and matching verifier and stride. No account index is a contract input.
contract PERC20PrivateLog {
    ITriCipherVerifier public immutable verifier;
    bytes32 public immutable registry;
    uint256 public immutable stride;
    uint256 public height;
    mapping(uint256 => bytes32) public prefix;
    mapping(bytes32 => bool) public spent;

    error BadContext();
    error BadProof();
    error TagUsed();

    // Records appear only on success. The most recent prefix, rather than
    // the proof's historical reference, authenticates the next append.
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

    constructor(address backend, bytes32 directory, uint32 bound) {
        if (backend.code.length == 0 || directory == 0 || bound == 0) revert BadContext();
        verifier = ITriCipherVerifier(backend);
        registry = directory;
        stride = bound;
    }

    // Each proof binds two consecutive registered prefixes and the blinded
    // opening passed between proofs. Every call must start at genesis.
    function _check(bytes calldata proofs, bytes32[] calldata x, uint256 head) private view returns (uint256) {
        uint256 count = x.length / 15;
        if (count == 0 || count * 15 != x.length || proofs.length == 0 || proofs.length % count != 0) {
            revert BadContext();
        }
        uint256 width = proofs.length / count;
        for (uint256 i; i < count; ++i) {
            bytes32[] calldata part = x[i * 15:i * 15 + 15];
            _context(part, i * stride, i == 0 ? bytes32(0) : x[i * 15 - 7], i + 1 == count, head);
            if (!verifier.verify(proofs[i * width:(i + 1) * width], part)) revert BadProof();
        }
        return x.length - 6;
    }

    function _context(bytes32[] calldata part, uint256 at, bytes32 link, bool last, uint256 head) private view {
        for (uint256 j; j < 15; ++j) {
            if (uint256(part[j]) >= Grumpkin.FIELD_MODULUS) revert BadContext();
        }
        uint256 end = uint256(part[4]);
        if (
            uint256(part[0]) != block.chainid || uint256(part[1]) != uint160(address(this)) || part[2] != registry
                || uint256(part[3]) != at || end > head || prefix[at] != part[5] || prefix[end] != part[6]
                || part[7] != link || last != (part[8] == 0) || end < at || end - at > stride
                || (!last && end - at != stride) || (at > 0 && end == at)
        ) revert BadContext();
    }

    function settle(bytes calldata proofs, bytes32[] calldata x) external returns (bool) {
        uint256 head = height;
        if (head >= type(uint64).max || x.length < 15) revert BadContext();
        bytes32 tag = x[x.length - 6];
        if (tag == 0 || spent[tag]) revert TagUsed();
        uint256 j = _check(proofs, x, head);
        uint64 debit = uint64(uint256(x[j + 2]));
        bytes32 digest = bytes32(uint256(sha256(abi.encodePacked(prefix[head], tag, x[j + 1], debit))) >> 8);
        spent[tag] = true;
        height = head + 1;
        prefix[head + 1] = digest;
        emit Appended(head + 1, tag, x[j + 1], debit, x[j + 3], x[j + 4], uint64(uint256(x[j + 5])), digest);
        return true;
    }
}
