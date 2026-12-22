use crate::{encrypt, Key, main, N, opens, Pair, point, scalar_from_u64, spend_tag};
use std::embedded_curve_ops::fixed_base_scalar_mul;

// Only test fixtures use short public secrets and deterministic coins.
pub(crate) fn sample(
    keys: [u64; N],
    funds: [u64; N],
    counts: [u64; N],
    randomness: [[u64; 2]; N],
) -> ([Key; N], [Pair; N]) {
    let mut pks = [[0; 2]; N];
    let mut pairs = [[0; 8]; N];
    for i in 0..N {
        let key = fixed_base_scalar_mul(scalar_from_u64(keys[i]));
        pks[i] = [key.x, key.y];
        let b = encrypt(
            fixed_base_scalar_mul(scalar_from_u64(funds[i])),
            scalar_from_u64(randomness[i][0]),
            key,
        );
        let v = encrypt(
            fixed_base_scalar_mul(scalar_from_u64(counts[i])),
            scalar_from_u64(randomness[i][1]),
            key,
        );
        pairs[i] = [b[0], b[1], b[2], b[3], v[0], v[1], v[2], v[3]];
    }
    (pks, pairs)
}

fn sample_keys() -> [u64; N] {
    let mut xs = [0; N];
    for i in 0..N {
        xs[i] = 7 + i as u64;
    }
    xs
}

fn sample_coins(first: Field) -> [[Key; 2]; N] {
    let mut coins = [[[0; 2]; 2]; N];
    for i in 0..N {
        let base = first + 2 * i as Field;
        coins[i] = [[base, 0], [base + 1, 0]];
    }
    coins
}

fn attempt(
    payer: u32,
    payee: u32,
    key: Field,
    funds: u64,
    version: u64,
    amount: u64,
    coin: Field,
) -> (Field, [Pair; N]) {
    let (keys, state) = sample(sample_keys(), [100; N], [0; N], [[13, 0]; N]);
    let coins = sample_coins(coin);
    main(
        31337,
        0x1234,
        keys,
        state,
        payer,
        payee,
        [key, 0],
        funds,
        version,
        amount,
        coins,
    )
}

#[test]
fn every_ordered_pair() {
    let keys: [u64; N] = sample_keys();
    for i in 0..N {
        for j in 0..N {
            if i != j {
                let (tag, updates) = attempt(i, j, keys[i] as Field, 100, 0, 40, 41);
                assert(tag == spend_tag(31337, 0x1234, [keys[i] as Field, 0], 0));
                for k in 0..N {
                    let a = updates[k];
                    let sk = scalar_from_u64(keys[k]);
                    assert(opens(
                        point([a[4], a[5]]),
                        point([a[6], a[7]]),
                        sk,
                        if i == k { 1 } else { 0 },
                    ));
                    if k == i {
                        assert(opens(
                            crate::negate(point([a[0], a[1]])),
                            crate::negate(point([a[2], a[3]])),
                            sk,
                            40,
                        ));
                    } else {
                        assert(opens(
                            point([a[0], a[1]]),
                            point([a[2], a[3]]),
                            sk,
                            if j == k { 40 } else { 0 },
                        ));
                    }
                }
            }
        }
    }
}

#[test]
fn version_tags() {
    let tag = attempt(0, 1, 7, 100, 0, 30, 41).0;
    assert(tag == attempt(0, 3, 7, 100, 0, 80, 67).0);
    assert(tag != spend_tag(31337, 0x1234, [7, 0], 1));
    assert(tag != spend_tag(31338, 0x1234, [7, 0], 0));
    assert(tag != spend_tag(31337, 0x1235, [7, 0], 0));
}

#[test(should_fail_with = "wrong version")]
fn rejects_fake_version() {
    let _ = attempt(0, 1, 7, 100, 1, 50, 41);
}
#[test(should_fail_with = "wrong balance")]
fn rejects_fake_balance() {
    let _ = attempt(0, 1, 7, 101, 0, 50, 41);
}
#[test(should_fail_with = "wrong payer")]
fn rejects_wrong_owner() {
    let _ = attempt(1, 0, 7, 100, 0, 50, 41);
}
#[test(should_fail_with = "invalid roles")]
fn rejects_self() {
    let _ = attempt(0, 0, 7, 100, 0, 50, 41);
}
#[test(should_fail_with = "invalid roles")]
fn rejects_missing_recipient() {
    let _ = attempt(0, N, 7, 100, 0, 50, 41);
}
#[test(should_fail_with = "invalid amount")]
fn rejects_overdraft() {
    let _ = attempt(0, 1, 7, 100, 0, 101, 41);
}
#[test(should_fail_with = "invalid amount")]
fn rejects_zero_transfer() {
    let _ = attempt(0, 1, 7, 100, 0, 0, 41);
}
#[test(should_fail_with = "zero scalar")]
fn rejects_zero_coin() {
    let _ = attempt(0, 1, 7, 100, 0, 1, 0);
}

#[test(should_fail_with = "version exhausted")]
fn rejects_exhausted_counter() {
    let _ = attempt(0, 1, 7, 100, 18446744073709551615, 1, 41);
}

#[test]
fn high_limb_and_full_balance() {
    let secret: Key = [7, 1];
    let key = fixed_base_scalar_mul(crate::valid_scalar(secret));
    let amount: u64 = 18446744073709551615;
    let (mut keys, mut state) = sample(sample_keys(), [0; N], [0; N], [[13, 0]; N]);
    keys[0] = [key.x, key.y];
    let b = encrypt(
        fixed_base_scalar_mul(scalar_from_u64(amount)),
        scalar_from_u64(13),
        key,
    );
    state[0] = [b[0], b[1], b[2], b[3], 0, 0, 0, 0];
    let coins = sample_coins(41);
    let (tag, _) = main(
        31337,
        0x1234,
        keys,
        state,
        0,
        1,
        secret,
        amount,
        0,
        amount,
        coins,
    );
    assert(tag != spend_tag(31337, 0x1234, [7, 0], 0));
}
