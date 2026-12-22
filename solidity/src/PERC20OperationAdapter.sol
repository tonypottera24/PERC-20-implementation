// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

interface ITriCipherVerifier {
    function verify(bytes calldata proof, bytes32[] calldata publicInputs) external view returns (bool);
}

/// @notice Affine Grumpkin arithmetic over the BN254 scalar field.
/// @dev The (0, 0) pair is the identity encoding used by Noir's embedded curve operations.
library Grumpkin {
    uint256 internal constant FIELD_MODULUS =
        21888242871839275222246405745257275088548364400416034343698204186575808495617;
    uint256 private constant INVERSE_EXPONENT = FIELD_MODULUS - 2;

    error InvalidPoint();
    error ModularInverseFailed();

    struct Point {
        uint256 x;
        uint256 y;
    }

    function identity() internal pure returns (Point memory) {
        return Point({x: 0, y: 0});
    }

    function isIdentity(Point memory point) internal pure returns (bool) {
        return point.x == 0 && point.y == 0;
    }

    function isOnCurve(Point memory point) internal pure returns (bool) {
        if (isIdentity(point)) return true;
        if (point.x >= FIELD_MODULUS || point.y >= FIELD_MODULUS) return false;

        uint256 lhs = mulmod(point.y, point.y, FIELD_MODULUS);
        uint256 xSquared = mulmod(point.x, point.x, FIELD_MODULUS);
        uint256 xCubed = mulmod(xSquared, point.x, FIELD_MODULUS);
        uint256 rhs = addmod(xCubed, FIELD_MODULUS - 17, FIELD_MODULUS);
        return lhs == rhs;
    }

    function equal(Point memory left, Point memory right) internal pure returns (bool) {
        return left.x == right.x && left.y == right.y;
    }

    function negate(Point memory point) internal pure returns (Point memory) {
        if (isIdentity(point)) return point;
        return Point({x: point.x, y: point.y == 0 ? 0 : FIELD_MODULUS - point.y});
    }

    function add(Point memory left, Point memory right) internal view returns (Point memory result) {
        if (isIdentity(left)) return right;
        if (isIdentity(right)) return left;
        if (!isOnCurve(left) || !isOnCurve(right)) revert InvalidPoint();

        uint256 slope;
        if (left.x == right.x) {
            if (addmod(left.y, right.y, FIELD_MODULUS) == 0) return identity();

            uint256 numerator = mulmod(3, mulmod(left.x, left.x, FIELD_MODULUS), FIELD_MODULUS);
            uint256 denominator = mulmod(2, left.y, FIELD_MODULUS);
            slope = mulmod(numerator, _inverse(denominator), FIELD_MODULUS);
        } else {
            uint256 numerator = _subtract(right.y, left.y);
            uint256 denominator = _subtract(right.x, left.x);
            slope = mulmod(numerator, _inverse(denominator), FIELD_MODULUS);
        }

        uint256 x = _subtract(_subtract(mulmod(slope, slope, FIELD_MODULUS), left.x), right.x);
        uint256 y = _subtract(mulmod(slope, _subtract(left.x, x), FIELD_MODULUS), left.y);
        result = Point({x: x, y: y});
    }

    function _subtract(uint256 left, uint256 right) private pure returns (uint256) {
        return addmod(left, FIELD_MODULUS - right, FIELD_MODULUS);
    }

    function _inverse(uint256 value) private view returns (uint256 inverse) {
        if (value == 0) revert ModularInverseFailed();

        uint256[6] memory input = [uint256(32), 32, 32, value, INVERSE_EXPONENT, FIELD_MODULUS];
        uint256[1] memory output;
        bool succeeded;
        assembly {
            succeeded := staticcall(gas(), 5, input, 0xc0, output, 0x20)
        }
        if (!succeeded || output[0] == 0) revert ModularInverseFailed();
        return output[0];
    }
}

/// @notice Executable adapter for the paper's two-party confidential operations.
/// @dev Uses a fixed history capacity per deployment. Capacity zero selects the
///      unbounded, ID-indexed control for comparison.
contract PERC20OperationAdapter {
    using Grumpkin for Grumpkin.Point;

    uint8 public constant OP_TRANSFER = 1;
    uint8 public constant OP_APPROVE = 2;
    uint8 public constant OP_TRANSFER_FROM = 3;
    uint256 public constant PUBLIC_INPUT_COUNT = 23;

    error ZeroAddress();
    error UnauthorizedBootstrap();
    error GenesisAlreadyInitialized();
    error AccountAlreadyRegistered();
    error AccountNotRegistered(address account);
    error InvalidPublicKey();
    error InvalidCiphertext();
    error InvalidPublicInputCount(uint256 actual);
    error ContextChainMismatch();
    error ContextContractMismatch();
    error ContextOperationMismatch();
    error ContextSenderMismatch();
    error ContextCounterpartyMismatch();
    error ContextNonceMismatch();
    error NonceExhausted();
    error AllowanceSnapshotIdNotZero();
    error PublicKeyMismatch();
    error BoundNotAdmissible();
    error AllowanceBoundMismatch();
    error InvalidProof();

    struct Ciphertext {
        Grumpkin.Point r;
        Grumpkin.Point s;
    }

    struct Account {
        bool registered;
        Grumpkin.Point publicKey;
        Ciphertext balance;
        uint64 historyVersion;
        uint64 firstSnapshotId;
        uint64 latestSnapshotId;
    }

    struct Allowance {
        Ciphertext ownerView;
        Ciphertext receiverView;
    }

    ITriCipherVerifier public immutable verifier;
    address public immutable bootstrapAuthority;
    uint64 public immutable historyCapacity;
    bool public genesisInitialized;

    mapping(address account => Account) private accounts;
    mapping(address owner => mapping(address receiver => Allowance)) private allowances;
    mapping(address caller => uint64) public nonces;
    mapping(address account => mapping(uint64 index => bytes32 ciphertextHash)) private balanceHistory;

    event AccountRegistered(address indexed account, uint256 keyX, uint256 keyY);
    event ConfidentialTransfer(
        address indexed from,
        address indexed to,
        bytes32 senderCiphertextHash,
        bytes32 receiverCiphertextHash,
        uint64 nonce
    );
    event ConfidentialApproval(
        address indexed owner,
        address indexed receiver,
        bytes32 ownerCiphertextHash,
        bytes32 receiverCiphertextHash,
        uint64 nonce
    );
    event ConfidentialTransferFrom(
        address indexed owner,
        address indexed receiver,
        bytes32 ownerCiphertextHash,
        bytes32 receiverCiphertextHash,
        uint64 nonce
    );

    constructor(
        address verifierAddress,
        address initialHolder,
        Grumpkin.Point memory initialPublicKey,
        Ciphertext memory initialBalance,
        uint64 capacity
    ) {
        if (verifierAddress == address(0)) revert ZeroAddress();
        verifier = ITriCipherVerifier(verifierAddress);
        bootstrapAuthority = msg.sender;
        historyCapacity = capacity;

        if (initialHolder != address(0)) {
            genesisInitialized = true;
            _createAccount(initialHolder, initialPublicKey, initialBalance);
        }
    }

    /// @dev Supports an atomic constructor deployment in production and fixed-address
    ///      bytecode installation in the reproducible Anvil/Foundry harness.
    function initializeGenesis(
        address initialHolder,
        Grumpkin.Point calldata initialPublicKey,
        Ciphertext calldata initialBalance
    ) external {
        if (msg.sender != bootstrapAuthority) revert UnauthorizedBootstrap();
        if (genesisInitialized) revert GenesisAlreadyInitialized();
        if (initialHolder == address(0)) revert ZeroAddress();

        genesisInitialized = true;
        _createAccount(initialHolder, initialPublicKey, initialBalance);
    }

    /// @notice Registers the caller with an encrypted zero balance.
    /// @dev An outgoing TriCipher proof later proves possession of the corresponding secret key.
    function register(Grumpkin.Point calldata publicKey) external {
        if (msg.sender == address(0)) revert ZeroAddress();
        if (accounts[msg.sender].registered) revert AccountAlreadyRegistered();
        if (publicKey.isIdentity() || !publicKey.isOnCurve()) revert InvalidPublicKey();

        Ciphertext memory zero = _zeroCiphertext();
        _createAccount(msg.sender, publicKey, zero);
    }

    function transfer(address receiver, bytes calldata proof, bytes32[] calldata publicInputs) external returns (bool) {
        Account storage senderAccount = _registeredAccount(msg.sender);
        Account storage receiverAccount = _registeredAccount(receiver);
        uint64 nonce = _checkContextAndKeys(
            OP_TRANSFER, receiver, senderAccount.publicKey, receiverAccount.publicKey, publicInputs
        );

        Ciphertext memory senderAmount = _ciphertext(publicInputs, 10);
        Ciphertext memory receiverAmount = _ciphertext(publicInputs, 14);
        Ciphertext memory bound = _ciphertext(publicInputs, 18);
        if (!_isHistoricalBalance(msg.sender, uint256(publicInputs[22]), bound)) revert BoundNotAdmissible();
        _verifyProof(proof, publicInputs);

        senderAccount.balance = _subtractCiphertext(senderAccount.balance, senderAmount);
        receiverAccount.balance = _addCiphertext(receiverAccount.balance, receiverAmount);
        _resetHistory(msg.sender, senderAccount.balance);
        if (receiver != msg.sender) _insertHistory(receiver, receiverAccount.balance);

        _consumeNonce(msg.sender, nonce);
        emit ConfidentialTransfer(
            msg.sender, receiver, _ciphertextHash(senderAmount), _ciphertextHash(receiverAmount), nonce
        );
        return true;
    }

    function approve(address receiver, bytes calldata proof, bytes32[] calldata publicInputs) external returns (bool) {
        Account storage ownerAccount = _registeredAccount(msg.sender);
        Account storage receiverAccount = _registeredAccount(receiver);
        uint64 nonce =
            _checkContextAndKeys(OP_APPROVE, receiver, ownerAccount.publicKey, receiverAccount.publicKey, publicInputs);

        Ciphertext memory ownerAmount = _ciphertext(publicInputs, 10);
        Ciphertext memory receiverAmount = _ciphertext(publicInputs, 14);
        Ciphertext memory bound = _ciphertext(publicInputs, 18);
        if (!_isHistoricalBalance(msg.sender, uint256(publicInputs[22]), bound)) revert BoundNotAdmissible();
        _verifyProof(proof, publicInputs);

        Allowance storage previous = allowances[msg.sender][receiver];
        ownerAccount.balance = _addCiphertext(ownerAccount.balance, previous.ownerView);
        ownerAccount.balance = _subtractCiphertext(ownerAccount.balance, ownerAmount);
        previous.ownerView = ownerAmount;
        previous.receiverView = receiverAmount;
        _resetHistory(msg.sender, ownerAccount.balance);

        _consumeNonce(msg.sender, nonce);
        emit ConfidentialApproval(
            msg.sender, receiver, _ciphertextHash(ownerAmount), _ciphertextHash(receiverAmount), nonce
        );
        return true;
    }

    /// @notice The allowance receiver withdraws privately from `owner` into its own balance.
    /// @dev The current two-key relation cannot express standard ERC-20's third-party `to` role.
    function transferFrom(address owner, bytes calldata proof, bytes32[] calldata publicInputs)
        external
        returns (bool)
    {
        Account storage receiverAccount = _registeredAccount(msg.sender);
        Account storage ownerAccount = _registeredAccount(owner);
        uint64 nonce = _checkContextAndKeys(
            OP_TRANSFER_FROM, owner, receiverAccount.publicKey, ownerAccount.publicKey, publicInputs
        );

        Ciphertext memory receiverAmount = _ciphertext(publicInputs, 10);
        Ciphertext memory ownerAmount = _ciphertext(publicInputs, 14);
        Ciphertext memory bound = _ciphertext(publicInputs, 18);
        if (publicInputs[22] != bytes32(0)) revert AllowanceSnapshotIdNotZero();
        Allowance storage current = allowances[owner][msg.sender];
        if (!_ciphertextsEqual(bound, current.receiverView)) revert AllowanceBoundMismatch();
        _verifyProof(proof, publicInputs);

        current.receiverView = _subtractCiphertext(current.receiverView, receiverAmount);
        current.ownerView = _subtractCiphertext(current.ownerView, ownerAmount);
        receiverAccount.balance = _addCiphertext(receiverAccount.balance, receiverAmount);
        _resetHistory(msg.sender, receiverAccount.balance);

        _consumeNonce(msg.sender, nonce);
        emit ConfidentialTransferFrom(
            owner, msg.sender, _ciphertextHash(ownerAmount), _ciphertextHash(receiverAmount), nonce
        );
        return true;
    }

    function account(address accountAddress)
        external
        view
        returns (bool registered, Grumpkin.Point memory publicKey, Ciphertext memory balance, uint64 historyVersion)
    {
        Account storage stored = accounts[accountAddress];
        return (stored.registered, stored.publicKey, stored.balance, stored.historyVersion);
    }

    function allowance(address owner, address receiver)
        external
        view
        returns (Ciphertext memory ownerView, Ciphertext memory receiverView)
    {
        Allowance storage stored = allowances[owner][receiver];
        return (stored.ownerView, stored.receiverView);
    }

    function snapshotRange(address accountAddress) external view returns (uint64 first, uint64 latest) {
        Account storage stored = _registeredAccount(accountAddress);
        return (_firstLiveSnapshotId(stored), stored.latestSnapshotId);
    }

    function isHistoricalBalance(address accountAddress, uint64 snapshotId, Ciphertext calldata ciphertext)
        external
        view
        returns (bool)
    {
        return _isHistoricalBalance(accountAddress, snapshotId, ciphertext);
    }

    function _checkContextAndKeys(
        uint8 expectedOperation,
        address expectedCounterparty,
        Grumpkin.Point memory expectedKey1,
        Grumpkin.Point memory expectedKey2,
        bytes32[] calldata publicInputs
    ) private view returns (uint64 nonce) {
        if (publicInputs.length != PUBLIC_INPUT_COUNT) {
            revert InvalidPublicInputCount(publicInputs.length);
        }
        if (uint256(publicInputs[0]) != block.chainid) revert ContextChainMismatch();
        if (uint256(publicInputs[1]) != uint160(address(this))) revert ContextContractMismatch();
        if (uint256(publicInputs[2]) != expectedOperation) revert ContextOperationMismatch();
        if (uint256(publicInputs[3]) != uint160(msg.sender)) revert ContextSenderMismatch();
        if (uint256(publicInputs[4]) != uint160(expectedCounterparty)) {
            revert ContextCounterpartyMismatch();
        }

        nonce = nonces[msg.sender];
        if (uint256(publicInputs[5]) != nonce) revert ContextNonceMismatch();
        if (!_point(publicInputs, 6).equal(expectedKey1)) revert PublicKeyMismatch();
        if (!_point(publicInputs, 8).equal(expectedKey2)) revert PublicKeyMismatch();
    }

    function _verifyProof(bytes calldata proof, bytes32[] calldata publicInputs) private view {
        bool accepted;
        try verifier.verify(proof, publicInputs) returns (bool result) {
            accepted = result;
        } catch {
            revert InvalidProof();
        }
        if (!accepted) revert InvalidProof();
    }

    function _consumeNonce(address caller, uint64 nonce) internal {
        if (nonce == type(uint64).max) revert NonceExhausted();
        nonces[caller] = nonce + 1;
    }

    function _createAccount(address accountAddress, Grumpkin.Point memory publicKey, Ciphertext memory initialBalance)
        private
    {
        if (accountAddress == address(0)) revert ZeroAddress();
        if (accounts[accountAddress].registered) revert AccountAlreadyRegistered();
        if (publicKey.isIdentity() || !publicKey.isOnCurve()) revert InvalidPublicKey();
        if (!_validCiphertext(initialBalance)) revert InvalidCiphertext();

        Account storage created = accounts[accountAddress];
        created.registered = true;
        created.publicKey = publicKey;
        created.balance = initialBalance;
        created.historyVersion = 1;
        balanceHistory[accountAddress][0] = _ciphertextHash(initialBalance);
        emit AccountRegistered(accountAddress, publicKey.x, publicKey.y);
    }

    function _registeredAccount(address accountAddress) internal view returns (Account storage stored) {
        stored = accounts[accountAddress];
        if (!stored.registered) revert AccountNotRegistered(accountAddress);
    }

    function _resetHistory(address accountAddress, Ciphertext memory currentBalance) internal {
        Account storage stored = accounts[accountAddress];
        stored.historyVersion += 1;
        _insertHistory(accountAddress, currentBalance);
        stored.firstSnapshotId = stored.latestSnapshotId;
    }

    function _insertHistory(address accountAddress, Ciphertext memory currentBalance) internal {
        Account storage stored = accounts[accountAddress];
        uint64 id = stored.latestSnapshotId + 1;
        stored.latestSnapshotId = id;
        balanceHistory[accountAddress][_slot(id)] = _ciphertextHash(currentBalance);
    }

    function _firstLiveSnapshotId(Account storage stored) private view returns (uint64 first) {
        first = stored.firstSnapshotId;
        uint64 capacity = historyCapacity;
        uint64 latest = stored.latestSnapshotId;
        if (capacity != 0 && latest - first >= capacity) first = latest - capacity + 1;
    }

    function _slot(uint64 id) private view returns (uint64) {
        uint64 capacity = historyCapacity;
        return capacity == 0 ? id : id % capacity;
    }

    function _isHistoricalBalance(address accountAddress, uint256 snapshotId, Ciphertext memory ciphertext)
        internal
        view
        returns (bool)
    {
        Account storage stored = accounts[accountAddress];
        if (!stored.registered || snapshotId > stored.latestSnapshotId || snapshotId < _firstLiveSnapshotId(stored)) {
            return false;
        }
        return balanceHistory[accountAddress][_slot(uint64(snapshotId))] == _ciphertextHash(ciphertext);
    }

    function _point(bytes32[] calldata publicInputs, uint256 offset) internal pure returns (Grumpkin.Point memory) {
        return Grumpkin.Point({x: uint256(publicInputs[offset]), y: uint256(publicInputs[offset + 1])});
    }

    function _ciphertext(bytes32[] calldata publicInputs, uint256 offset) internal pure returns (Ciphertext memory) {
        return Ciphertext({r: _point(publicInputs, offset), s: _point(publicInputs, offset + 2)});
    }

    function _zeroCiphertext() private pure returns (Ciphertext memory) {
        Grumpkin.Point memory zero = Grumpkin.identity();
        return Ciphertext({r: zero, s: zero});
    }

    function _validCiphertext(Ciphertext memory ciphertext) private pure returns (bool) {
        return ciphertext.r.isOnCurve() && ciphertext.s.isOnCurve();
    }

    function _addCiphertext(Ciphertext memory left, Ciphertext memory right) internal view returns (Ciphertext memory) {
        return Ciphertext({r: left.r.add(right.r), s: left.s.add(right.s)});
    }

    function _subtractCiphertext(Ciphertext memory left, Ciphertext memory right)
        internal
        view
        returns (Ciphertext memory)
    {
        return Ciphertext({r: left.r.add(right.r.negate()), s: left.s.add(right.s.negate())});
    }

    function _ciphertextsEqual(Ciphertext memory left, Ciphertext memory right) private pure returns (bool) {
        return left.r.equal(right.r) && left.s.equal(right.s);
    }

    function _ciphertextHash(Ciphertext memory ciphertext) private pure returns (bytes32) {
        return keccak256(abi.encode(ciphertext.r.x, ciphertext.r.y, ciphertext.s.x, ciphertext.s.y));
    }
}
