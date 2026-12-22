// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Grumpkin, ITriCipherVerifier, PERC20OperationAdapter} from "./PERC20OperationAdapter.sol";

/// @notice Experimental transfer path with a hidden recipient within four public candidates.
contract PERC20PrivateRecipientAdapter is PERC20OperationAdapter {
    using Grumpkin for Grumpkin.Point;

    uint256 public constant CANDIDATE_COUNT = 4;
    uint256 public constant PRIVATE_RECIPIENT_INPUT_COUNT = 43;

    uint256 private constant SENDER_KEY = 5;
    uint256 private constant DEBIT = 7;
    uint256 private constant BOUND = 11;
    uint256 private constant CANDIDATES = 15;
    uint256 private constant CANDIDATE_KEYS = 19;
    uint256 private constant CREDITS = 27;

    ITriCipherVerifier public immutable recipientVerifier;

    error InvalidCandidateSet();
    error DuplicateEncryptionKey();

    event PrivateRecipientTransfer(address indexed sender, uint64 nonce, address[4] candidates);

    constructor(address transferVerifier, address privateVerifier, uint64 capacity)
        PERC20OperationAdapter(
            transferVerifier,
            address(0),
            Grumpkin.Point(0, 0),
            Ciphertext(Grumpkin.Point(0, 0), Grumpkin.Point(0, 0)),
            capacity
        )
    {
        if (privateVerifier == address(0)) {
            revert ZeroAddress();
        }
        recipientVerifier = ITriCipherVerifier(privateVerifier);
    }

    function transferPrivateRecipient(bytes calldata proof, bytes32[] calldata inputs) external returns (bool) {
        if (inputs.length != PRIVATE_RECIPIENT_INPUT_COUNT) revert InvalidPublicInputCount(inputs.length);
        if (uint256(inputs[0]) != block.chainid) revert ContextChainMismatch();
        if (uint256(inputs[1]) != uint160(address(this))) revert ContextContractMismatch();
        if (uint256(inputs[2]) != uint160(msg.sender)) revert ContextSenderMismatch();
        uint64 nonce = nonces[msg.sender];
        if (uint256(inputs[3]) != nonce) revert ContextNonceMismatch();

        Account storage sender = _registeredAccount(msg.sender);
        if (!_point(inputs, SENDER_KEY).equal(sender.publicKey)) revert PublicKeyMismatch();
        if (!_isHistoricalBalance(msg.sender, uint256(inputs[4]), _ciphertext(inputs, BOUND))) {
            revert BoundNotAdmissible();
        }
        address[4] memory candidates = _validateCandidates(inputs, sender.publicKey);
        bool accepted;
        try recipientVerifier.verify(proof, inputs) returns (bool result) {
            accepted = result;
        } catch {
            revert InvalidProof();
        }
        if (!accepted) revert InvalidProof();

        sender.balance = _subtractCiphertext(sender.balance, _ciphertext(inputs, DEBIT));
        _resetHistory(msg.sender, sender.balance);
        for (uint256 i = 0; i < CANDIDATE_COUNT; i++) {
            Account storage candidate = _registeredAccount(candidates[i]);
            candidate.balance = _addCiphertext(candidate.balance, _ciphertext(inputs, CREDITS + 4 * i));
            _insertHistory(candidates[i], candidate.balance);
        }
        _consumeNonce(msg.sender, nonce);
        emit PrivateRecipientTransfer(msg.sender, nonce, candidates);
        return true;
    }

    function _validateCandidates(bytes32[] calldata inputs, Grumpkin.Point memory senderKey)
        private
        view
        returns (address[4] memory candidates)
    {
        Grumpkin.Point[4] memory keys;
        uint256 previous;
        for (uint256 i = 0; i < CANDIDATE_COUNT; i++) {
            uint256 raw = uint256(inputs[CANDIDATES + i]);
            if (raw <= previous || raw > type(uint160).max || raw == uint160(msg.sender)) {
                revert InvalidCandidateSet();
            }
            address candidate = address(uint160(raw));
            Grumpkin.Point memory key = _point(inputs, CANDIDATE_KEYS + 2 * i);
            if (!key.equal(_registeredAccount(candidate).publicKey)) revert PublicKeyMismatch();
            if (key.equal(senderKey)) revert DuplicateEncryptionKey();
            for (uint256 j = 0; j < i; j++) {
                if (key.equal(keys[j])) revert DuplicateEncryptionKey();
            }
            keys[i] = key;
            candidates[i] = candidate;
            previous = raw;
        }
    }
}
