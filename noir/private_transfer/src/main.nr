use std::embedded_curve_ops::{
    embedded_curve_add, EmbeddedCurvePoint, EmbeddedCurveScalar, fixed_base_scalar_mul,
    multi_scalar_mul,
};
use std::hash::blake2s;

mod size;
mod mode;
use size::N;
type Key = [Field; 2];
type Pair = [Field; 8]; // balance (R,S), then outgoing version (R,S)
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

// Fixed-width big-endian encoding. Only the last output byte is dropped so
// the public tag is a canonical field element. The snapshot is deliberately
// absent: all authorizations for one outgoing version have to collide.
fn spend_tag(chain: u64, pool: Field, secret: Key, version: u64) -> Field {
    let mut data: [u8; 84] = [0; 84];
    let label = "PERC20-SPEND-v01".as_bytes();
    let lo: [u8; 16] = secret[0].to_be_bytes();
    let hi: [u8; 16] = secret[1].to_be_bytes();
    let network: [u8; 8] = (chain as Field).to_be_bytes();
    let address: [u8; 20] = pool.to_be_bytes();
    let counter: [u8; 8] = (version as Field).to_be_bytes();
    for i in 0..16 {
        data[i] = label[i];
        data[44 + i] = hi[i];
        data[60 + i] = lo[i];
    }
    for i in 0..8 {
        data[16 + i] = network[i];
        data[76 + i] = counter[i];
    }
    for i in 0..20 {
        data[24 + i] = address[i];
    }
    let digest = blake2s(data);
    let mut result: Field = 0;
    for i in 0..31 {
        result = result * 256 + digest[i] as Field;
    }
    result
}

fn negate(p: EmbeddedCurvePoint) -> EmbeddedCurvePoint {
    EmbeddedCurvePoint { x: p.x, y: -p.y }
}

fn opens(
    r: EmbeddedCurvePoint,
    s: EmbeddedCurvePoint,
    secret: EmbeddedCurveScalar,
    value: u64,
) -> bool {
    let shared = multi_scalar_mul([r], [secret]);
    let opened = embedded_curve_add(s, negate(shared));
    let expected = fixed_base_scalar_mul(scalar_from_u64(value));
    (opened.x == expected.x) & (opened.y == expected.y)
}

fn encrypt(
    message: EmbeddedCurvePoint,
    random: EmbeddedCurveScalar,
    key: EmbeddedCurvePoint,
) -> [Field; 4] {
    let r = fixed_base_scalar_mul(random);
    let s = embedded_curve_add(message, multi_scalar_mul([key], [random]));
    [r.x, r.y, s.x, s.y]
}

fn main(
    chain: pub u64,
    pool: pub Field,
    keys: pub [Key; N],
    snapshot: pub [Pair; N],
    payer: u32,
    payee: u32,
    secret: Key,
    balance: u64,
    version: u64,
    amount: u64,
    coins: [[Key; 2]; N],
) -> pub (Field, [Pair; N]) {
    pool.assert_max_bit_size::<160>();
    assert((chain != 0) & (pool != 0), "invalid domain");
    assert((payer < N) & (payee < N) & (payer != payee), "invalid roles");
    assert(((amount > 0) | mode::CANCEL) & (amount <= balance), "invalid amount");
    assert(version < 18446744073709551615, "version exhausted");
    let sk = valid_scalar(secret);
    let own_key = fixed_base_scalar_mul(sk);
    assert(keys[payer] == [own_key.x, own_key.y], "wrong payer");
    let a = snapshot[payer];
    assert(opens(point([a[0], a[1]]), point([a[2], a[3]]), sk, balance), "wrong balance");
    assert(opens(point([a[4], a[5]]), point([a[6], a[7]]), sk, version), "wrong version");

    let value = fixed_base_scalar_mul(scalar_from_u64(amount));
    let zero = EmbeddedCurvePoint { x: 0, y: 0 };
    let one = fixed_base_scalar_mul(scalar_from_u64(1));
    let mut updates = [[0; 8]; N];
    for i in 0..N {
        let delta = if i == payer {
            negate(value)
        } else if i == payee {
            value
        } else {
            zero
        };
        let step = if i == payer { one } else { zero };
        let credit = encrypt(delta, valid_scalar(coins[i][0]), point(keys[i]));
        let bump = encrypt(step, valid_scalar(coins[i][1]), point(keys[i]));
        updates[i] =
            [credit[0], credit[1], credit[2], credit[3], bump[0], bump[1], bump[2], bump[3]];
    }
    (spend_tag(chain, pool, secret, version), updates)
}

mod tests;
