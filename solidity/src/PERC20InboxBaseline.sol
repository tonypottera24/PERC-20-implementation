// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {Grumpkin, ITriCipherVerifier, PERC20OperationAdapter} from "./PERC20OperationAdapter.sol";

/// @notice Transfer-only EVM comparison for holder-controlled activation of credited funds.
contract PERC20InboxBaseline {
    using Grumpkin for Grumpkin.Point;

    struct Account {
        bool registered;
        Grumpkin.Point publicKey;
        PERC20OperationAdapter.Ciphertext spending;
        PERC20OperationAdapter.Ciphertext inbox;
        uint64 version;
        uint64 nonce;
    }

    ITriCipherVerifier public immutable verifier;
    address public immutable bootstrapAuthority;
    bool private initialized;
    mapping(address => Account) private accounts;

    error RegistrationFailed();
    error ContextMismatch();
    error BoundNotAdmissible();
    error InvalidProof();
    error EmptyInbox();

    event AccountRegistered(address indexed account, uint256 keyX, uint256 keyY);
    event ConfidentialTransfer(
        address indexed from,
        address indexed to,
        bytes32 senderCiphertextHash,
        bytes32 receiverCiphertextHash,
        uint64 nonce
    );
    event InboxMerged(address indexed account, uint64 spendingVersion);

    constructor(address verifierAddress) {
        verifier = ITriCipherVerifier(verifierAddress);
        bootstrapAuthority = msg.sender;
    }

    function initializeGenesis(
        address initialHolder,
        Grumpkin.Point calldata initialPublicKey,
        PERC20OperationAdapter.Ciphertext calldata initialBalance
    ) external {
        if (msg.sender != bootstrapAuthority || initialized) {
            revert RegistrationFailed();
        }
        if (!initialBalance.r.isOnCurve() || !initialBalance.s.isOnCurve()) revert RegistrationFailed();
        _register(initialHolder, initialPublicKey);
        accounts[initialHolder].spending = initialBalance;
        initialized = true;
    }

    function register(Grumpkin.Point calldata publicKey) external {
        _register(msg.sender, publicKey);
    }

    function transfer(address receiver, bytes calldata proof, bytes32[] calldata inputs) external returns (bool) {
        Account storage sender = accounts[msg.sender];
        Account storage recipient = accounts[receiver];
        _checkContext(receiver, sender, recipient, inputs);
        PERC20OperationAdapter.Ciphertext memory bound = _ciphertext(inputs, 18);
        if (uint256(inputs[22]) != sender.version || _hash(bound) != _hash(sender.spending)) {
            revert BoundNotAdmissible();
        }
        if (!verifier.verify(proof, inputs)) revert InvalidProof();

        PERC20OperationAdapter.Ciphertext memory debit = _ciphertext(inputs, 10);
        PERC20OperationAdapter.Ciphertext memory credit = _ciphertext(inputs, 14);
        sender.spending.r = sender.spending.r.add(debit.r.negate());
        sender.spending.s = sender.spending.s.add(debit.s.negate());
        if (msg.sender == receiver) {
            sender.spending.r = sender.spending.r.add(credit.r);
            sender.spending.s = sender.spending.s.add(credit.s);
        } else {
            recipient.inbox.r = recipient.inbox.r.add(credit.r);
            recipient.inbox.s = recipient.inbox.s.add(credit.s);
        }
        sender.version += 1;
        emit ConfidentialTransfer(msg.sender, receiver, _hash(debit), _hash(credit), sender.nonce);
        sender.nonce += 1;
        return true;
    }

    function mergeInbox() external {
        Account storage holder = accounts[msg.sender];
        if (holder.inbox.r.isIdentity() && holder.inbox.s.isIdentity()) revert EmptyInbox();
        holder.spending.r = holder.spending.r.add(holder.inbox.r);
        holder.spending.s = holder.spending.s.add(holder.inbox.s);
        delete holder.inbox;
        holder.version += 1;
        emit InboxMerged(msg.sender, holder.version);
    }

    function _register(address accountAddress, Grumpkin.Point calldata key) private {
        if (accountAddress == address(0) || accounts[accountAddress].registered || key.isIdentity() || !key.isOnCurve())
        {
            revert RegistrationFailed();
        }
        accounts[accountAddress].registered = true;
        accounts[accountAddress].publicKey = key;
        emit AccountRegistered(accountAddress, key.x, key.y);
    }

    function _checkContext(
        address receiver,
        Account storage sender,
        Account storage recipient,
        bytes32[] calldata inputs
    ) private view {
        if (
            inputs.length != 23 || !sender.registered || !recipient.registered || uint256(inputs[0]) != block.chainid
                || uint256(inputs[1]) != uint160(address(this)) || uint256(inputs[2]) != 1
                || uint256(inputs[3]) != uint160(msg.sender) || uint256(inputs[4]) != uint160(receiver)
                || uint256(inputs[5]) != sender.nonce || uint256(inputs[6]) != sender.publicKey.x
                || uint256(inputs[7]) != sender.publicKey.y || uint256(inputs[8]) != recipient.publicKey.x
                || uint256(inputs[9]) != recipient.publicKey.y
        ) revert ContextMismatch();
    }

    function _ciphertext(bytes32[] calldata inputs, uint256 offset)
        private
        pure
        returns (PERC20OperationAdapter.Ciphertext memory)
    {
        return PERC20OperationAdapter.Ciphertext({
            r: Grumpkin.Point(uint256(inputs[offset]), uint256(inputs[offset + 1])),
            s: Grumpkin.Point(uint256(inputs[offset + 2]), uint256(inputs[offset + 3]))
        });
    }

    function _hash(PERC20OperationAdapter.Ciphertext memory value) private pure returns (bytes32) {
        return keccak256(abi.encode(value.r.x, value.r.y, value.s.x, value.s.y));
    }
}
