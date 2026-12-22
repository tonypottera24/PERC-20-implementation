use std::embedded_curve_ops::{
    embedded_curve_add, EmbeddedCurvePoint, EmbeddedCurveScalar, fixed_base_scalar_mul,
    multi_scalar_mul,
};
use std::hash::pedersen_hash;

struct ElGamalCiphertext {
    r: EmbeddedCurvePoint,
    s: EmbeddedCurvePoint,
}

global GRUMPKIN_SCALAR_MODULUS_LOW: Field = 201385395114098847380338600778089168199;
global GRUMPKIN_SCALAR_MODULUS_HIGH: Field = 64323764613183177041862057485226039389;
global CONTEXT_DOMAIN_TAG: Field = 0x5045524332305f5452494349504845525f5632;
global OP_TRANSFER: u8 = 1;
global OP_APPROVE: u8 = 2;
global OP_TRANSFER_FROM: u8 = 3;

fn scalar_from_u64(value: u64) -> EmbeddedCurveScalar {
    EmbeddedCurveScalar { lo: value as Field, hi: 0 }
}

fn negate(point: EmbeddedCurvePoint) -> EmbeddedCurvePoint {
    EmbeddedCurvePoint { x: point.x, y: -point.y }
}

fn points_equal(lhs: EmbeddedCurvePoint, rhs: EmbeddedCurvePoint) -> bool {
    (lhs.x == rhs.x) & (lhs.y == rhs.y)
}

fn assert_valid_scalar(scalar: EmbeddedCurveScalar) {
    scalar.lo.assert_max_bit_size::<128>();
    scalar.hi.assert_max_bit_size::<128>();
    assert((scalar.lo != 0) | (scalar.hi != 0), "scalar must be non-zero");

    let high_is_smaller = scalar.hi.lt(GRUMPKIN_SCALAR_MODULUS_HIGH);
    let high_is_equal_and_low_is_smaller =
        (scalar.hi == GRUMPKIN_SCALAR_MODULUS_HIGH) & scalar.lo.lt(GRUMPKIN_SCALAR_MODULUS_LOW);
    assert(high_is_smaller | high_is_equal_and_low_is_smaller, "scalar is not canonical");
}

fn encrypt_for_test(
    value: u64,
    randomness: EmbeddedCurveScalar,
    public_key: EmbeddedCurvePoint,
) -> ElGamalCiphertext {
    let r = fixed_base_scalar_mul(randomness);
    let encoded_value = fixed_base_scalar_mul(scalar_from_u64(value));
    let shared_secret = multi_scalar_mul([public_key], [randomness]);
    let s = embedded_curve_add(encoded_value, shared_secret);
    ElGamalCiphertext { r, s }
}

fn decrypt(ciphertext: ElGamalCiphertext, secret_key: EmbeddedCurveScalar) -> EmbeddedCurvePoint {
    let shared_secret = multi_scalar_mul([ciphertext.r], [secret_key]);
    embedded_curve_add(ciphertext.s, negate(shared_secret))
}

fn assert_ciphertext_encrypts(
    ciphertext: ElGamalCiphertext,
    public_key: EmbeddedCurvePoint,
    value: u64,
    randomness: EmbeddedCurveScalar,
) {
    assert_valid_scalar(randomness);
    let expected = encrypt_for_test(value, randomness, public_key);
    assert(points_equal(ciphertext.r, expected.r), "ciphertext R does not match randomness");
    assert(points_equal(ciphertext.s, expected.s), "ciphertext S does not match plaintext");
}

fn context_digest(
    chain_id: u64,
    contract_address: Field,
    operation: u8,
    sender: Field,
    counterparty: Field,
    nonce: u64,
    snapshot_id: u64,
) -> Field {
    pedersen_hash([
        CONTEXT_DOMAIN_TAG,
        chain_id as Field,
        contract_address,
        operation as Field,
        sender,
        counterparty,
        nonce as Field,
        snapshot_id as Field,
    ])
}

fn assert_context(
    chain_id: u64,
    contract_address: Field,
    operation: u8,
    sender: Field,
    counterparty: Field,
    nonce: u64,
    snapshot_id: u64,
    digest_witness: Field,
) {
    contract_address.assert_max_bit_size::<160>();
    sender.assert_max_bit_size::<160>();
    counterparty.assert_max_bit_size::<160>();
    assert(chain_id != 0, "chain ID must be non-zero");
    assert(contract_address != 0, "contract address must be non-zero");
    assert(sender != 0, "sender must be non-zero");
    assert(counterparty != 0, "counterparty must be non-zero");
    assert(
        (operation == OP_TRANSFER) | (operation == OP_APPROVE) | (operation == OP_TRANSFER_FROM),
        "unsupported operation",
    );
    assert(
        (operation != OP_TRANSFER_FROM) | (snapshot_id == 0),
        "allowance snapshot ID must be zero",
    );
    assert(
        digest_witness
            == context_digest(
                chain_id,
                contract_address,
                operation,
                sender,
                counterparty,
                nonce,
                snapshot_id,
            ),
        "context digest mismatch",
    );
}

fn assert_tricipher(
    chain_id: u64,
    contract_address: Field,
    operation: u8,
    sender: Field,
    counterparty: Field,
    nonce: u64,
    snapshot_id: u64,
    key_1: EmbeddedCurvePoint,
    key_2: EmbeddedCurvePoint,
    ciphertext_1: ElGamalCiphertext,
    ciphertext_2: ElGamalCiphertext,
    bound_ciphertext: ElGamalCiphertext,
    secret_key_1: EmbeddedCurveScalar,
    amount: u64,
    bound: u64,
    randomness_1: EmbeddedCurveScalar,
    randomness_2: EmbeddedCurveScalar,
    digest_witness: Field,
) {
    assert_context(
        chain_id,
        contract_address,
        operation,
        sender,
        counterparty,
        nonce,
        snapshot_id,
        digest_witness,
    );

    assert_valid_scalar(secret_key_1);
    let expected_key_1 = fixed_base_scalar_mul(secret_key_1);
    assert(points_equal(key_1, expected_key_1), "secret key does not match key 1");

    assert_ciphertext_encrypts(ciphertext_1, key_1, amount, randomness_1);
    assert_ciphertext_encrypts(ciphertext_2, key_2, amount, randomness_2);

    let decrypted_bound = decrypt(bound_ciphertext, secret_key_1);
    let expected_bound = fixed_base_scalar_mul(scalar_from_u64(bound));
    assert(
        points_equal(decrypted_bound, expected_bound),
        "bound opening does not match ciphertext",
    );

    assert(amount <= bound, "amount exceeds bound");
}

fn main(
    chain_id: pub u64,
    contract_address: pub Field,
    operation: pub u8,
    sender: pub Field,
    counterparty: pub Field,
    nonce: pub u64,
    key_1_x: pub Field,
    key_1_y: pub Field,
    key_2_x: pub Field,
    key_2_y: pub Field,
    ciphertext_1_r_x: pub Field,
    ciphertext_1_r_y: pub Field,
    ciphertext_1_s_x: pub Field,
    ciphertext_1_s_y: pub Field,
    ciphertext_2_r_x: pub Field,
    ciphertext_2_r_y: pub Field,
    ciphertext_2_s_x: pub Field,
    ciphertext_2_s_y: pub Field,
    bound_r_x: pub Field,
    bound_r_y: pub Field,
    bound_s_x: pub Field,
    bound_s_y: pub Field,
    snapshot_id: pub u64,
    secret_key_1_low: Field,
    secret_key_1_high: Field,
    amount: u64,
    bound: u64,
    randomness_1_low: Field,
    randomness_1_high: Field,
    randomness_2_low: Field,
    randomness_2_high: Field,
    context_digest_witness: Field,
) {
    let key_1 = EmbeddedCurvePoint { x: key_1_x, y: key_1_y };
    let key_2 = EmbeddedCurvePoint { x: key_2_x, y: key_2_y };
    let ciphertext_1 = ElGamalCiphertext {
        r: EmbeddedCurvePoint { x: ciphertext_1_r_x, y: ciphertext_1_r_y },
        s: EmbeddedCurvePoint { x: ciphertext_1_s_x, y: ciphertext_1_s_y },
    };
    let ciphertext_2 = ElGamalCiphertext {
        r: EmbeddedCurvePoint { x: ciphertext_2_r_x, y: ciphertext_2_r_y },
        s: EmbeddedCurvePoint { x: ciphertext_2_s_x, y: ciphertext_2_s_y },
    };
    let bound_ciphertext = ElGamalCiphertext {
        r: EmbeddedCurvePoint { x: bound_r_x, y: bound_r_y },
        s: EmbeddedCurvePoint { x: bound_s_x, y: bound_s_y },
    };

    assert_tricipher(
        chain_id,
        contract_address,
        operation,
        sender,
        counterparty,
        nonce,
        snapshot_id,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        EmbeddedCurveScalar { lo: secret_key_1_low, hi: secret_key_1_high },
        amount,
        bound,
        EmbeddedCurveScalar { lo: randomness_1_low, hi: randomness_1_high },
        EmbeddedCurveScalar { lo: randomness_2_low, hi: randomness_2_high },
        context_digest_witness,
    );
}

fn run_valid_case(operation: u8, key_1_secret: u64, key_2_secret: u64, amount: u64, bound: u64) {
    let secret_key_1 = scalar_from_u64(key_1_secret);
    let key_1 = fixed_base_scalar_mul(secret_key_1);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(key_2_secret));
    let ciphertext_1 = encrypt_for_test(amount, scalar_from_u64(11), key_1);
    let ciphertext_2 = encrypt_for_test(amount, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(bound, scalar_from_u64(13), key_1);
    let digest = context_digest(31337, 0x1234, operation, 0x1111, 0x2222, 7, 0);

    assert_tricipher(
        31337,
        0x1234,
        operation,
        0x1111,
        0x2222,
        7,
        0,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        secret_key_1,
        amount,
        bound,
        scalar_from_u64(11),
        scalar_from_u64(19),
        digest,
    );
}

#[test]
fn accepts_transfer() {
    run_valid_case(OP_TRANSFER, 7, 17, 40, 100);
}

#[test]
fn accepts_approve() {
    run_valid_case(OP_APPROVE, 7, 17, 60, 100);
}

#[test]
fn accepts_transfer_from() {
    run_valid_case(OP_TRANSFER_FROM, 17, 7, 25, 50);
}

#[test]
fn accepts_equal_amount_and_bound() {
    run_valid_case(OP_TRANSFER, 7, 17, 100, 100);
}

#[test]
fn accepts_u64_maximum_when_equal() {
    let maximum = 18_446_744_073_709_551_615_u64;
    run_valid_case(OP_TRANSFER, 7, 17, maximum, maximum);
}

#[test(should_fail)]
fn rejects_amount_above_bound() {
    run_valid_case(OP_TRANSFER, 7, 17, 101, 100);
}

#[test(should_fail)]
fn rejects_cross_key_plaintext_mismatch() {
    let secret_key_1 = scalar_from_u64(7);
    let key_1 = fixed_base_scalar_mul(secret_key_1);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(17));
    let ciphertext_1 = encrypt_for_test(40, scalar_from_u64(11), key_1);
    let ciphertext_2 = encrypt_for_test(41, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), key_1);
    let digest = context_digest(31337, 0x1234, OP_TRANSFER, 0x1111, 0x2222, 7, 0);

    assert_tricipher(
        31337,
        0x1234,
        OP_TRANSFER,
        0x1111,
        0x2222,
        7,
        0,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        secret_key_1,
        40,
        100,
        scalar_from_u64(11),
        scalar_from_u64(19),
        digest,
    );
}

#[test(should_fail)]
fn rejects_wrong_secret_key() {
    let correct_secret_key = scalar_from_u64(7);
    let key_1 = fixed_base_scalar_mul(correct_secret_key);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(17));
    let ciphertext_1 = encrypt_for_test(40, scalar_from_u64(11), key_1);
    let ciphertext_2 = encrypt_for_test(40, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), key_1);
    let digest = context_digest(31337, 0x1234, OP_TRANSFER, 0x1111, 0x2222, 7, 0);

    assert_tricipher(
        31337,
        0x1234,
        OP_TRANSFER,
        0x1111,
        0x2222,
        7,
        0,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        scalar_from_u64(8),
        40,
        100,
        scalar_from_u64(11),
        scalar_from_u64(19),
        digest,
    );
}

#[test(should_fail)]
fn rejects_false_bound_opening() {
    let secret_key_1 = scalar_from_u64(7);
    let key_1 = fixed_base_scalar_mul(secret_key_1);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(17));
    let ciphertext_1 = encrypt_for_test(40, scalar_from_u64(11), key_1);
    let ciphertext_2 = encrypt_for_test(40, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(99, scalar_from_u64(13), key_1);
    let digest = context_digest(31337, 0x1234, OP_TRANSFER, 0x1111, 0x2222, 7, 0);

    assert_tricipher(
        31337,
        0x1234,
        OP_TRANSFER,
        0x1111,
        0x2222,
        7,
        0,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        secret_key_1,
        40,
        100,
        scalar_from_u64(11),
        scalar_from_u64(19),
        digest,
    );
}

#[test(should_fail)]
fn rejects_wrong_randomness() {
    let secret_key_1 = scalar_from_u64(7);
    let key_1 = fixed_base_scalar_mul(secret_key_1);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(17));
    let ciphertext_1 = encrypt_for_test(40, scalar_from_u64(12), key_1);
    let ciphertext_2 = encrypt_for_test(40, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), key_1);
    let digest = context_digest(31337, 0x1234, OP_TRANSFER, 0x1111, 0x2222, 7, 0);

    assert_tricipher(
        31337,
        0x1234,
        OP_TRANSFER,
        0x1111,
        0x2222,
        7,
        0,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        secret_key_1,
        40,
        100,
        scalar_from_u64(11),
        scalar_from_u64(19),
        digest,
    );
}

#[test(should_fail)]
fn rejects_zero_randomness() {
    let secret_key_1 = scalar_from_u64(7);
    let key_1 = fixed_base_scalar_mul(secret_key_1);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(17));
    let ciphertext_1 = encrypt_for_test(40, scalar_from_u64(0), key_1);
    let ciphertext_2 = encrypt_for_test(40, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), key_1);
    let digest = context_digest(31337, 0x1234, OP_TRANSFER, 0x1111, 0x2222, 7, 0);

    assert_tricipher(
        31337,
        0x1234,
        OP_TRANSFER,
        0x1111,
        0x2222,
        7,
        0,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        secret_key_1,
        40,
        100,
        scalar_from_u64(0),
        scalar_from_u64(19),
        digest,
    );
}

#[test(should_fail)]
fn rejects_wrong_context_digest() {
    let secret_key_1 = scalar_from_u64(7);
    let key_1 = fixed_base_scalar_mul(secret_key_1);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(17));
    let ciphertext_1 = encrypt_for_test(40, scalar_from_u64(11), key_1);
    let ciphertext_2 = encrypt_for_test(40, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), key_1);
    let digest = context_digest(31337, 0x1234, OP_TRANSFER, 0x1111, 0x2222, 7, 0);

    assert_tricipher(
        31337,
        0x1234,
        OP_TRANSFER,
        0x1111,
        0x2222,
        7,
        0,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        secret_key_1,
        40,
        100,
        scalar_from_u64(11),
        scalar_from_u64(19),
        digest + 1,
    );
}

#[test(should_fail)]
fn rejects_unsupported_operation() {
    run_valid_case(4, 7, 17, 40, 100);
}

#[test(should_fail)]
fn rejects_oversized_address() {
    let secret_key_1 = scalar_from_u64(7);
    let key_1 = fixed_base_scalar_mul(secret_key_1);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(17));
    let ciphertext_1 = encrypt_for_test(40, scalar_from_u64(11), key_1);
    let ciphertext_2 = encrypt_for_test(40, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), key_1);
    let oversized_address = 1461501637330902918203684832716283019655932542976;
    let digest = context_digest(31337, oversized_address, OP_TRANSFER, 0x1111, 0x2222, 7, 0);

    assert_tricipher(
        31337,
        oversized_address,
        OP_TRANSFER,
        0x1111,
        0x2222,
        7,
        0,
        key_1,
        key_2,
        ciphertext_1,
        ciphertext_2,
        bound_ciphertext,
        secret_key_1,
        40,
        100,
        scalar_from_u64(11),
        scalar_from_u64(19),
        digest,
    );
}

#[test]
fn prints_reference_fixture() {
    let secret_key_1 = scalar_from_u64(7);
    let key_1 = fixed_base_scalar_mul(secret_key_1);
    let key_2 = fixed_base_scalar_mul(scalar_from_u64(17));
    let ciphertext_1 = encrypt_for_test(40, scalar_from_u64(11), key_1);
    let ciphertext_2 = encrypt_for_test(40, scalar_from_u64(19), key_2);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), key_1);
    let digest = context_digest(31337, 0x1234, OP_TRANSFER, 0x1111, 0x2222, 7, 0);

    println(key_1.x);
    println(key_1.y);
    println(key_2.x);
    println(key_2.y);
    println(ciphertext_1.r.x);
    println(ciphertext_1.r.y);
    println(ciphertext_1.s.x);
    println(ciphertext_1.s.y);
    println(ciphertext_2.r.x);
    println(ciphertext_2.r.y);
    println(ciphertext_2.s.x);
    println(ciphertext_2.s.y);
    println(bound_ciphertext.r.x);
    println(bound_ciphertext.r.y);
    println(bound_ciphertext.s.x);
    println(bound_ciphertext.s.y);
    println(digest);
}
