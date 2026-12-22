// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Grumpkin, ITriCipherVerifier} from "./PERC20OperationAdapter.sol";

/// @notice Experimental transfer-only ledger for a fixed cohort of encryption keys.
/// @dev A separate ledger prevents an ordinary public debit from bypassing the
///      hidden version schedule. Genesis amounts and the supply bound are trusted.
abstract contract PrivateTransferCore {
    using Grumpkin for Grumpkin.Point;

    uint256 public immutable members;
    uint256 public immutable INPUT_COUNT;
    uint256 private immutable TAG;
    uint256 private immutable DELTAS;
    uint256 private immutable ACCOUNT_DATA;
    ITriCipherVerifier public immutable verifier;
    address public immutable initializer;
    uint256 public immutable network;

    // Two words per key, followed by each member's balance and version ciphertexts.
    bytes32[] public live;
    // Index zero is genesis. Every other key is a consumed nullifier and its
    // value authenticates the complete post-state. Never clear older entries.
    mapping(bytes32 tag => bytes32 digest) public checkpoint;

    error BadGenesis();
    error BadContext();
    error UnknownSnapshot();
    error TagUsed();
    error BadProof();
    error NonCanonicalInput();

    event Initialized(bytes32 digest);
    event Settled(bytes32 indexed nullifier, bytes32 digest);

    constructor(address zkVerifier, uint256 n) {
        if (n != 4 && n != 8 && n != 16) revert BadContext();
        members = n;
        ACCOUNT_DATA = 2 * n;
        TAG = 2 + 10 * n;
        DELTAS = 3 + 10 * n;
        INPUT_COUNT = 3 + 18 * n;
        if (zkVerifier.code.length == 0) revert BadContext();
        initializer = msg.sender;
        verifier = ITriCipherVerifier(zkVerifier);
        network = block.chainid;
    }

    function _initialize(bytes32[] memory initial) internal {
        if (msg.sender != initializer || checkpoint[0] != 0 || initial.length != 10 * members) revert BadGenesis();
        for (uint256 i; i < members; ++i) {
            Grumpkin.Point memory key = Grumpkin.Point(uint256(initial[2 * i]), uint256(initial[2 * i + 1]));
            if (!key.isOnCurve() || key.isIdentity()) revert BadGenesis();
            for (uint256 j; j < i; ++j) {
                if (initial[2 * j] == initial[2 * i] && initial[2 * j + 1] == initial[2 * i + 1]) revert BadGenesis();
            }
            uint256 start = ACCOUNT_DATA + 8 * i;
            for (uint256 j = start; j < start + 4; j += 2) {
                if (!Grumpkin.Point(uint256(initial[j]), uint256(initial[j + 1])).isOnCurve()) revert BadGenesis();
                if (initial[j + 4] != 0 || initial[j + 5] != 0) revert BadGenesis();
            }
        }
        live = initial;
        checkpoint[0] = _digest(initial);
        emit Initialized(checkpoint[0]);
    }

    /// @dev Any relayer can deliver the exact proof. An anchor identifies
    ///      historical public inputs, never a destination for the new balances.
    function settle(bytes32 anchor, bytes calldata proof, bytes32[] calldata inputs) external returns (bool) {
        if (
            inputs.length != INPUT_COUNT || block.chainid != network || uint256(inputs[0]) != network
                || uint256(inputs[1]) != uint160(address(this))
        ) revert BadContext();
        bytes32 tag = inputs[TAG];
        if (tag == 0 || checkpoint[tag] != 0) revert TagUsed();
        bytes32 root = checkpoint[anchor];
        if (root == 0 || root != keccak256(abi.encodePacked(inputs[2:TAG]))) revert UnknownSnapshot();
        // Do not allow two byte representations of a scalar to index different slots.
        for (uint256 i = TAG; i < INPUT_COUNT; ++i) {
            if (uint256(inputs[i]) >= Grumpkin.FIELD_MODULUS) revert NonCanonicalInput();
        }
        try verifier.verify(proof, inputs) returns (bool valid) {
            if (!valid) revert BadProof();
        } catch {
            revert BadProof();
        }

        bytes32[] memory current = live;
        for (uint256 i; i < 8 * members; i += 2) {
            uint256 j = ACCOUNT_DATA + i;
            Grumpkin.Point memory oldPoint = Grumpkin.Point(uint256(current[j]), uint256(current[j + 1]));
            Grumpkin.Point memory delta = Grumpkin.Point(uint256(inputs[DELTAS + i]), uint256(inputs[DELTAS + i + 1]));
            if (!delta.isOnCurve()) revert BadProof();
            Grumpkin.Point memory next = oldPoint.add(delta);
            current[j] = bytes32(next.x);
            current[j + 1] = bytes32(next.y);
            live[j] = current[j];
            live[j + 1] = current[j + 1];
        }
        bytes32 digest = _digest(current);
        checkpoint[tag] = digest;
        emit Settled(tag, digest);
        return true;
    }

    function _digest(bytes32[] memory words) private pure returns (bytes32 result) {
        result = keccak256(abi.encodePacked(words));
        if (result == 0) revert BadContext();
    }
}

/// @notice All sizes use the same runtime logic and their own generated verifier.
contract PERC20PrivatePool is PrivateTransferCore {
    constructor(address zkVerifier, uint256 n) PrivateTransferCore(zkVerifier, n) {}

    function initialize(bytes32[] calldata initial) external {
        _initialize(initial);
    }
}

/// @notice Retain the original four-member ABI for existing callers.
contract PERC20PrivateTransfer is PrivateTransferCore {
    constructor(address zkVerifier) PrivateTransferCore(zkVerifier, 4) {}

    function initialize(bytes32[40] calldata initial) external {
        bytes32[] memory words = new bytes32[](40);
        for (uint256 i; i < 40; ++i) {
            words[i] = initial[i];
        }
        _initialize(words);
    }
}
