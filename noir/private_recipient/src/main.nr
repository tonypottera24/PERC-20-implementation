use std::embedded_curve_ops::{
    embedded_curve_add, EmbeddedCurvePoint, EmbeddedCurveScalar, fixed_base_scalar_mul,
    multi_scalar_mul,
};
use std::hash::pedersen_hash;

global CANDIDATE_COUNT: u32 = 4;
global CONTEXT_DOMAIN_TAG: Field = 0x5045524332305f524543495049454e545f5631;
global GRUMPKIN_SCALAR_MODULUS_LOW: Field = 201385395114098847380338600778089168199;
global GRUMPKIN_SCALAR_MODULUS_HIGH: Field = 64323764613183177041862057485226039389;

fn scalar_from_u64(value: u64) -> EmbeddedCurveScalar {
    EmbeddedCurveScalar { lo: value as Field, hi: 0 }
}

fn valid_scalar(raw: [Field; 2]) -> EmbeddedCurveScalar {
    let low = raw[0];
    let high = raw[1];
    low.assert_max_bit_size::<128>();
    high.assert_max_bit_size::<128>();
    assert((low != 0) | (high != 0), "zero scalar");
    assert(
        high.lt(GRUMPKIN_SCALAR_MODULUS_HIGH)
            | ((high == GRUMPKIN_SCALAR_MODULUS_HIGH) & low.lt(GRUMPKIN_SCALAR_MODULUS_LOW)),
        "scalar is not canonical",
    );
    EmbeddedCurveScalar { lo: low, hi: high }
}

fn point(raw: [Field; 2]) -> EmbeddedCurvePoint {
    EmbeddedCurvePoint { x: raw[0], y: raw[1] }
}

fn encrypt(value: u64, randomness: EmbeddedCurveScalar, key: EmbeddedCurvePoint) -> [Field; 4] {
    let r = fixed_base_scalar_mul(randomness);
    let value_point = fixed_base_scalar_mul(scalar_from_u64(value));
    let shared = multi_scalar_mul([key], [randomness]);
    let s = embedded_curve_add(value_point, shared);
    [r.x, r.y, s.x, s.y]
}

fn context_digest(
    chain_id: u64,
    contract_address: Field,
    sender: Field,
    nonce: u64,
    snapshot_id: u64,
    candidates: [Field; CANDIDATE_COUNT],
) -> Field {
    pedersen_hash([
        CONTEXT_DOMAIN_TAG,
        chain_id as Field,
        contract_address,
        sender,
        nonce as Field,
        snapshot_id as Field,
        candidates[0],
        candidates[1],
        candidates[2],
        candidates[3],
    ])
}

fn main(
    chain_id: pub u64,
    contract_address: pub Field,
    sender: pub Field,
    nonce: pub u64,
    snapshot_id: pub u64,
    sender_key: pub [Field; 2],
    debit: pub [Field; 4],
    bound_ciphertext: pub [Field; 4],
    candidates: pub [Field; CANDIDATE_COUNT],
    candidate_keys: pub [[Field; 2]; CANDIDATE_COUNT],
    credits: pub [[Field; 4]; CANDIDATE_COUNT],
    sender_secret: [Field; 2],
    recipient: u32,
    amount: u64,
    bound: u64,
    debit_randomness: [Field; 2],
    credit_randomness: [[Field; 2]; CANDIDATE_COUNT],
    context_digest_witness: Field,
) {
    contract_address.assert_max_bit_size::<160>();
    sender.assert_max_bit_size::<160>();
    assert(chain_id != 0, "zero chain ID");
    assert(contract_address != 0, "zero contract address");
    assert(sender != 0, "zero sender");
    assert(
        context_digest_witness
            == context_digest(
                chain_id,
                contract_address,
                sender,
                nonce,
                snapshot_id,
                candidates,
            ),
        "context digest mismatch",
    );

    assert(recipient < CANDIDATE_COUNT, "recipient index outside candidate set");
    assert(amount > 0, "zero transfer");
    assert(amount <= bound, "amount exceeds bound");
    let secret = valid_scalar(sender_secret);
    let expected_key = fixed_base_scalar_mul(secret);
    assert(sender_key == [expected_key.x, expected_key.y], "wrong sender key");

    let bound_r = point([bound_ciphertext[0], bound_ciphertext[1]]);
    let bound_s = point([bound_ciphertext[2], bound_ciphertext[3]]);
    let shared = multi_scalar_mul([bound_r], [secret]);
    let opened = embedded_curve_add(bound_s, EmbeddedCurvePoint { x: shared.x, y: -shared.y });
    let expected_bound = fixed_base_scalar_mul(scalar_from_u64(bound));
    assert(
        (opened.x == expected_bound.x) & (opened.y == expected_bound.y),
        "bound opening does not match ciphertext",
    );

    assert(
        debit == encrypt(amount, valid_scalar(debit_randomness), point(sender_key)),
        "wrong debit",
    );
    for index in 0..CANDIDATE_COUNT {
        let value = if index == recipient { amount } else { 0 };
        assert(
            credits[index]
                == encrypt(
                    value,
                    valid_scalar(credit_randomness[index]),
                    point(candidate_keys[index]),
                ),
            "wrong candidate credit",
        );
    }
}

mod fixtures;
