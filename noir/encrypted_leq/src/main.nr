use std::embedded_curve_ops::{
    embedded_curve_add, EmbeddedCurvePoint, EmbeddedCurveScalar, fixed_base_scalar_mul,
    multi_scalar_mul,
};

struct ElGamalCiphertext {
    r: EmbeddedCurvePoint,
    s: EmbeddedCurvePoint,
}

// Grumpkin's scalar-field modulus, split into 128-bit little-endian limbs.
global GRUMPKIN_SCALAR_MODULUS_LOW: Field = 201385395114098847380338600778089168199;
global GRUMPKIN_SCALAR_MODULUS_HIGH: Field = 64323764613183177041862057485226039389;

fn scalar_from_u64(value: u64) -> EmbeddedCurveScalar {
    EmbeddedCurveScalar { lo: value as Field, hi: 0 }
}

fn negate(point: EmbeddedCurvePoint) -> EmbeddedCurvePoint {
    EmbeddedCurvePoint { x: point.x, y: -point.y }
}

fn points_equal(lhs: EmbeddedCurvePoint, rhs: EmbeddedCurvePoint) -> bool {
    (lhs.x == rhs.x) & (lhs.y == rhs.y)
}

fn decrypt(ciphertext: ElGamalCiphertext, secret_key: EmbeddedCurveScalar) -> EmbeddedCurvePoint {
    let shared_secret = multi_scalar_mul([ciphertext.r], [secret_key]);
    embedded_curve_add(ciphertext.s, negate(shared_secret))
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

fn assert_encrypted_leq(
    public_key: EmbeddedCurvePoint,
    amount_ciphertext: ElGamalCiphertext,
    bound_ciphertext: ElGamalCiphertext,
    secret_key: EmbeddedCurveScalar,
    amount: u64,
    balance: u64,
) {
    // The embedded-curve API represents a scalar as two 128-bit limbs. Make
    // that representation explicit, reject zero, and require the canonical
    // representation below the Grumpkin scalar-field modulus.
    secret_key.lo.assert_max_bit_size::<128>();
    secret_key.hi.assert_max_bit_size::<128>();
    assert((secret_key.lo != 0) | (secret_key.hi != 0), "secret key must be non-zero");
    let high_is_smaller = secret_key.hi.lt(GRUMPKIN_SCALAR_MODULUS_HIGH);
    let high_is_equal_and_low_is_smaller = (secret_key.hi == GRUMPKIN_SCALAR_MODULUS_HIGH)
        & secret_key.lo.lt(GRUMPKIN_SCALAR_MODULUS_LOW);
    assert(high_is_smaller | high_is_equal_and_low_is_smaller, "secret key is not canonical");

    let expected_public_key = fixed_base_scalar_mul(secret_key);
    assert(points_equal(public_key, expected_public_key), "secret key does not match public key");

    let decrypted_amount = decrypt(amount_ciphertext, secret_key);
    let expected_amount = fixed_base_scalar_mul(scalar_from_u64(amount));
    assert(
        points_equal(decrypted_amount, expected_amount),
        "amount opening does not match ciphertext",
    );

    let decrypted_balance = decrypt(bound_ciphertext, secret_key);
    let expected_balance = fixed_base_scalar_mul(scalar_from_u64(balance));
    assert(
        points_equal(decrypted_balance, expected_balance),
        "balance opening does not match ciphertext",
    );

    assert(amount <= balance, "amount exceeds balance");
}

fn main(
    public_key_x: pub Field,
    public_key_y: pub Field,
    amount_r_x: pub Field,
    amount_r_y: pub Field,
    amount_s_x: pub Field,
    amount_s_y: pub Field,
    bound_r_x: pub Field,
    bound_r_y: pub Field,
    bound_s_x: pub Field,
    bound_s_y: pub Field,
    secret_key_low: Field,
    secret_key_high: Field,
    amount: u64,
    balance: u64,
) {
    let public_key = EmbeddedCurvePoint { x: public_key_x, y: public_key_y };
    let amount_ciphertext = ElGamalCiphertext {
        r: EmbeddedCurvePoint { x: amount_r_x, y: amount_r_y },
        s: EmbeddedCurvePoint { x: amount_s_x, y: amount_s_y },
    };
    let bound_ciphertext = ElGamalCiphertext {
        r: EmbeddedCurvePoint { x: bound_r_x, y: bound_r_y },
        s: EmbeddedCurvePoint { x: bound_s_x, y: bound_s_y },
    };
    let secret_key = EmbeddedCurveScalar { lo: secret_key_low, hi: secret_key_high };

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        secret_key,
        amount,
        balance,
    );
}

#[test]
fn accepts_amount_below_balance() {
    let secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(secret_key);
    let amount_ciphertext = encrypt_for_test(40, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), public_key);

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        secret_key,
        40,
        100,
    );
}

#[test]
fn accepts_equal_amount_and_balance() {
    let secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(secret_key);
    let amount_ciphertext = encrypt_for_test(100, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), public_key);

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        secret_key,
        100,
        100,
    );
}

#[test(should_fail)]
fn rejects_amount_above_balance() {
    let secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(secret_key);
    let amount_ciphertext = encrypt_for_test(101, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), public_key);

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        secret_key,
        101,
        100,
    );
}

#[test(should_fail)]
fn rejects_wrong_secret_key() {
    let correct_secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(correct_secret_key);
    let amount_ciphertext = encrypt_for_test(40, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), public_key);

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        scalar_from_u64(8),
        40,
        100,
    );
}

#[test(should_fail)]
fn rejects_zero_secret_key() {
    let correct_secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(correct_secret_key);
    let amount_ciphertext = encrypt_for_test(40, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), public_key);

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        scalar_from_u64(0),
        40,
        100,
    );
}

#[test(should_fail)]
fn rejects_scalar_field_modulus_as_secret_key() {
    let correct_secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(correct_secret_key);
    let amount_ciphertext = encrypt_for_test(40, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), public_key);
    let non_canonical_secret_key =
        EmbeddedCurveScalar { lo: GRUMPKIN_SCALAR_MODULUS_LOW, hi: GRUMPKIN_SCALAR_MODULUS_HIGH };

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        non_canonical_secret_key,
        40,
        100,
    );
}

#[test(should_fail)]
fn rejects_false_amount_opening() {
    let secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(secret_key);
    let amount_ciphertext = encrypt_for_test(41, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), public_key);

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        secret_key,
        40,
        100,
    );
}

#[test(should_fail)]
fn rejects_false_balance_opening() {
    let secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(secret_key);
    let amount_ciphertext = encrypt_for_test(40, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(99, scalar_from_u64(13), public_key);

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        secret_key,
        40,
        100,
    );
}

#[test]
fn accepts_u64_maximum_when_equal() {
    let secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(secret_key);
    let maximum = 18_446_744_073_709_551_615_u64;
    let amount_ciphertext = encrypt_for_test(maximum, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(maximum, scalar_from_u64(13), public_key);

    assert_encrypted_leq(
        public_key,
        amount_ciphertext,
        bound_ciphertext,
        secret_key,
        maximum,
        maximum,
    );
}

#[test]
fn prints_reference_fixture() {
    let secret_key = scalar_from_u64(7);
    let public_key = fixed_base_scalar_mul(secret_key);
    let amount_ciphertext = encrypt_for_test(40, scalar_from_u64(11), public_key);
    let bound_ciphertext = encrypt_for_test(100, scalar_from_u64(13), public_key);

    println(public_key.x);
    println(public_key.y);
    println(amount_ciphertext.r.x);
    println(amount_ciphertext.r.y);
    println(amount_ciphertext.s.x);
    println(amount_ciphertext.s.y);
    println(bound_ciphertext.r.x);
    println(bound_ciphertext.r.y);
    println(bound_ciphertext.s.x);
    println(bound_ciphertext.s.y);
}
