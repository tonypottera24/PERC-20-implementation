// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Grumpkin, ITriCipherVerifier} from "./PERC20OperationAdapter.sol";

/// @notice Transfer-only registry with a common spend history for all ordered subsets.
/// @dev The initializer supplies certified keys, bounded balances and audited
///      width-specific verifiers. This experiment has no enrollment after genesis.
contract PERC20Overlap {
    using Grumpkin for Grumpkin.Point;

    address public immutable initializer = msg.sender;
    uint256 public immutable network = block.chainid;
    uint256 public size;
    mapping(uint256 => ITriCipherVerifier) public verifier;
    mapping(bytes32 => bytes32) public checkpoint;
    mapping(uint256 => bytes32[8]) private encoded;
    uint256 public loaded;
    bytes32 public immutable counterMask;
    mapping(uint256 => bytes32) public tree;
    mapping(bytes32 => bool) private registered;

    error BadGenesis();
    error BadContext();
    error BadSelection();
    error UnknownSnapshot();
    error TagUsed();
    error BadProof();
    error NonCanonicalInput();

    event Initialized(bytes32 digest);
    event Settled(bytes32 indexed nullifier, bytes32 digest);

    // The high bit is outside the canonical coordinate range. It keeps the
    // four initially zero counter words nonzero in storage only.
    constructor(bool preallocate) {
        counterMask = preallocate ? bytes32(uint256(1) << 255) : bytes32(0);
    }

    function start(uint256 n, uint256[] calldata widths, address[] calldata verifiers) external {
        if (
            msg.sender != initializer || size != 0 || n < 2 || n & (n - 1) != 0 || widths.length == 0
                || widths.length != verifiers.length
        ) revert BadGenesis();
        size = n;
        for (uint256 i; i < widths.length; ++i) {
            uint256 m = widths[i];
            if (m < 2 || m > n || verifiers[i].code.length == 0 || address(verifier[m]) != address(0)) {
                revert BadGenesis();
            }
            verifier[m] = ITriCipherVerifier(verifiers[i]);
        }
    }

    function append(bytes32[] calldata rows) external {
        uint256 count = rows.length / 10;
        if (msg.sender != initializer || count == 0 || count * 10 != rows.length || loaded + count > size) {
            revert BadGenesis();
        }
        for (uint256 r; r < count; ++r) {
            uint256 i = loaded + r;
            uint256 k = 10 * r;
            Grumpkin.Point memory key = Grumpkin.Point(uint256(rows[k]), uint256(rows[k + 1]));
            bytes32 id = sha256(abi.encode(key));
            if (key.isIdentity() || !key.isOnCurve() || registered[id]) revert BadGenesis();
            registered[id] = true;
            for (uint256 j; j < 4; j += 2) {
                uint256 a = k + 2 + j;
                if (
                    !Grumpkin.Point(uint256(rows[a]), uint256(rows[a + 1])).isOnCurve() || rows[a + 4] != 0
                        || rows[a + 5] != 0
                ) revert BadGenesis();
                encoded[i][j] = rows[a];
                encoded[i][j + 1] = rows[a + 1];
                encoded[i][j + 4] = counterMask;
                encoded[i][j + 5] = counterMask;
            }
            tree[size + i] = sha256(abi.encodePacked(rows[k:k + 10]));
        }
        loaded += count;
    }

    function seal() external {
        if (msg.sender != initializer || size == 0 || loaded != size || checkpoint[0] != 0) revert BadGenesis();
        for (uint256 i = size - 1; i > 0; --i) {
            _parent(i);
        }
        if (tree[1] == 0) revert BadGenesis();
        checkpoint[0] = tree[1];
        emit Initialized(tree[1]);
    }

    function _parent(uint256 k) private {
        tree[k] = sha256(abi.encode(tree[2 * k], tree[2 * k + 1]));
    }

    /// @dev Each row is two key words followed by eight ciphertext words.
    function _authenticate(bytes32 root, uint256[] calldata ids, bytes32[] calldata siblings, bytes32[] calldata inputs)
        private
        view
    {
        if (root == 0) revert UnknownSnapshot();
        uint256 m = ids.length;
        uint256[] memory pos = new uint256[](m);
        bytes32[] memory h = new bytes32[](m);
        for (uint256 i; i < m; ++i) {
            if (ids[i] >= size || (i > 0 && ids[i - 1] >= ids[i])) revert BadSelection();
            pos[i] = size + ids[i];
            uint256 k = 2 + 2 * i;
            uint256 a = 2 + 2 * m + 8 * i;
            h[i] = sha256(abi.encodePacked(inputs[k:k + 2], inputs[a:a + 8]));
        }
        if (_fold(pos, h, siblings) != root) revert UnknownSnapshot();
    }

    // Sorted positions are compacted in place. Each absent sibling consumes
    // exactly one frontier hash, in left-to-right order within each level.
    function _fold(uint256[] memory pos, bytes32[] memory h, bytes32[] calldata siblings)
        private
        pure
        returns (bytes32)
    {
        uint256 used;
        uint256 count = pos.length;
        while (pos[0] > 1) {
            uint256 out;
            for (uint256 i; i < count; ++i) {
                uint256 k = pos[i];
                bytes32 x = h[i];
                bytes32 y;
                if (k % 2 == 0 && i + 1 < count && pos[i + 1] == k + 1) {
                    y = h[++i];
                } else {
                    if (used == siblings.length) revert UnknownSnapshot();
                    y = siblings[used++];
                }
                h[out] = k % 2 == 0 ? sha256(abi.encode(x, y)) : sha256(abi.encode(y, x));
                pos[out++] = k / 2;
            }
            count = out;
        }
        if (used != siblings.length) revert UnknownSnapshot();
        return h[0];
    }

    function _toggle(bytes32[8] memory row) private view {
        for (uint256 j = 4; j < 8; ++j) {
            row[j] ^= counterMask;
        }
    }

    function live(uint256 id) public view returns (bytes32[8] memory row) {
        if (id >= loaded) revert BadSelection();
        row = encoded[id];
        _toggle(row);
    }

    function _apply(uint256 id, bytes32 x, bytes32 y, bytes32[] calldata delta) private {
        bytes32[8] memory row = live(id);
        for (uint256 j; j < 8; j += 2) {
            Grumpkin.Point memory d = Grumpkin.Point(uint256(delta[j]), uint256(delta[j + 1]));
            if (!d.isOnCurve()) revert BadProof();
            Grumpkin.Point memory p = Grumpkin.Point(uint256(row[j]), uint256(row[j + 1])).add(d);
            row[j] = bytes32(p.x);
            row[j + 1] = bytes32(p.y);
        }
        tree[size + id] = sha256(abi.encode(x, y, row));
        _toggle(row);
        encoded[id] = row;
    }

    function _update(uint256[] calldata ids, bytes32[] calldata inputs) private {
        uint256 count = ids.length;
        uint256[] memory pos = new uint256[](count);
        for (uint256 i; i < count; ++i) {
            uint256 a = 3 + 10 * count + 8 * i;
            _apply(ids[i], inputs[2 + 2 * i], inputs[3 + 2 * i], inputs[a:a + 8]);
            pos[i] = size + ids[i];
        }
        // Read untouched subtrees from the live tree, never the old multiproof.
        while (pos[0] > 1) {
            uint256 out;
            for (uint256 i; i < count; ++i) {
                uint256 k = pos[i] / 2;
                if (out > 0 && pos[out - 1] == k) continue;
                _parent(k);
                pos[out++] = k;
            }
            count = out;
        }
    }

    function settle(
        bytes32 anchor,
        uint256[] calldata ids,
        bytes32[] calldata siblings,
        bytes calldata proof,
        bytes32[] calldata inputs
    ) external returns (bool) {
        uint256 m = ids.length;
        if (
            address(verifier[m]) == address(0) || inputs.length != 3 + 18 * m || block.chainid != network
                || uint256(inputs[0]) != network || uint256(inputs[1]) != uint160(address(this))
        ) revert BadContext();
        bytes32 tag = inputs[2 + 10 * m];
        if (tag == 0 || checkpoint[tag] != 0) revert TagUsed();
        _authenticate(checkpoint[anchor], ids, siblings, inputs);
        for (uint256 i = 2 + 10 * m; i < inputs.length; ++i) {
            if (uint256(inputs[i]) >= Grumpkin.FIELD_MODULUS) revert NonCanonicalInput();
        }
        try verifier[m].verify(proof, inputs) returns (bool valid) {
            if (!valid) revert BadProof();
        } catch {
            revert BadProof();
        }
        _update(ids, inputs);
        bytes32 root = tree[1];
        if (root == 0) revert BadContext();
        checkpoint[tag] = root;
        emit Settled(tag, root);
        return true;
    }
}
