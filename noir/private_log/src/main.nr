use std::embedded_curve_ops::{
    EmbeddedCurvePoint, EmbeddedCurveScalar, fixed_base_scalar_mul, multi_scalar_mul,
};
use std::hash::{blake2s, sha256_compression};

mod size;
use size::{CAP, DEPTH};

type Point = [Field; 2];

// Field digests are the first 31 bytes in big-endian order.
fn trunc(d: [u8; 32]) -> Field {
    let mut result = 0;
    for i in 0..31 {
        result = result * 256 + d[i] as Field;
    }
    result
}

fn hash(domain: u8, a: Field, b: Field) -> Field {
    a.assert_max_bit_size::<248>();
    b.assert_max_bit_size::<248>();
    let l: [u8; 31] = a.to_be_bytes();
    let r: [u8; 31] = b.to_be_bytes();
    let mut block = [domain; 63];
    for i in 0..31 {
        block[1 + i] = l[i];
        block[32 + i] = r[i];
    }
    trunc(blake2s(block))
}

fn hash_point(domain: u8, q: Point) -> Field {
    let l: [u8; 32] = q[0].to_be_bytes();
    let r: [u8; 32] = q[1].to_be_bytes();
    let mut block = [domain; 65];
    for i in 0..32 {
        block[1 + i] = l[i];
        block[33 + i] = r[i];
    }
    trunc(blake2s(block))
}

fn scalar(raw: Point) -> EmbeddedCurveScalar {
    raw[0].assert_max_bit_size::<128>();
    raw[1].assert_max_bit_size::<128>();
    assert((raw[0] != 0) | (raw[1] != 0));
    let high: Field = 64323764613183177041862057485226039389;
    let low: Field = 201385395114098847380338600778089168199;
    assert(raw[1].lt(high) | ((raw[1] == high) & raw[0].lt(low)));
    EmbeddedCurveScalar { lo: raw[0], hi: raw[1] }
}

fn shared_point(q: Point, r: EmbeddedCurveScalar) -> Point {
    let p = multi_scalar_mul([EmbeddedCurvePoint { x: q[0], y: q[1] }], [r]);
    [p.x, p.y]
}

fn member(leaf: Field, id: u32, siblings: [Field; DEPTH]) -> Field {
    assert(id < (1 << DEPTH));
    let mut node = leaf;
    for i in 0..DEPTH {
        let right = ((id >> i) & 1) == 1;
        node = hash(
            4,
            if right { siblings[i] } else { node },
            if right { node } else { siblings[i] },
        );
    }
    node
}

fn words(x: Field) -> [u32; 8] {
    x.assert_max_bit_size::<248>();
    let b: [u8; 32] = x.to_be_bytes();
    let mut w = [0; 8];
    for i in 0..8 {
        for j in 0..4 {
            w[i] = (w[i] << 8) | b[4 * i + j] as u32;
        }
    }
    w
}

// SHA-256 on exactly 104 bytes, also computed by the EVM precompile.
// The ciphertext of the notification is proof-bound but not needed for replay.
fn extend(prev: Field, tag: Field, credit: Field, debit: u64) -> Field {
    let iv: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab,
        0x5be0cd19,
    ];
    let mut a = [0; 16];
    let mut b = [0; 16];
    let left = words(prev);
    let right = words(tag);
    let head = words(credit);
    for i in 0..8 {
        a[i] = left[i];
        a[8 + i] = right[i];
        b[i] = head[i];
    }
    b[8] = (debit >> 32) as u32;
    b[9] = debit as u32;
    b[10] = 0x80000000;
    b[15] = 832;
    let digest = sha256_compression(b, sha256_compression(a, iv));
    let mut result = 0;
    for i in 0..7 {
        result = result * 4294967296 + digest[i] as Field;
    }
    result * 16777216 + (digest[7] >> 8) as Field
}

fn commitment(leaf: Field, salt: Field, value: u64) -> Field {
    hash(8, leaf, hash(9, salt, value as Field))
}

fn link(leaf: Field, blind: Field, balance: u64, version: u64) -> Field {
    hash(
        12,
        hash(13, leaf, blind),
        (balance as Field) * 18446744073709551616 + version as Field,
    )
}

fn main(
    chain: pub u64,
    pool: pub Field,
    registry: pub Field,
    start: pub u64,
    height: pub u64,
    prior: pub Field,
    prefix: pub Field,
    before: pub Field,
    after: pub Field,
    old_blind: Field,
    new_blind: Field,
    carried: u64,
    count: u64,
    payer: u32,
    payee: u32,
    sender_path: [Field; DEPTH],
    recipient_path: [Field; DEPTH],
    initial: u64,
    secret: Field,
    sender_view: Point,
    receiver_view: Point,
    receiver_commit: Field,
    tags: [Field; CAP],
    credits: [Field; CAP],
    debits: [u64; CAP],
    amounts: [u64; CAP],
    salts: [Field; CAP],
    amount: u64,
    ephemeral: Point,
) -> pub (Field, Field, u64, Point, u64) {
    pool.assert_max_bit_size::<160>();
    assert((pool != 0) & (chain != 0) & (secret != 0));
    assert(payer != payee);
    let span = height - start;
    assert((span <= CAP as u64) & ((start == 0) | (span > 0)));
    let last = after == 0;
    assert(last | (span == CAP as u64));
    let me = hash(
        2,
        hash(1, secret, initial as Field),
        hash_point(3, sender_view),
    );
    let you = hash(2, receiver_commit, hash_point(3, receiver_view));
    assert(member(me, payer, sender_path) == registry, "sender enrollment");
    assert(member(you, payee, recipient_path) == registry, "recipient enrollment");
    let key = hash(
        5,
        secret,
        (chain as Field) * 0x10000000000000000000000000000000000000000 + pool,
    );
    let first = start == 0;
    assert(first == (before == 0));
    assert(!first | (prior == 0));
    assert(first | (before == link(me, old_blind, carried, count)), "wrong continuation");
    let mut balance = if first { initial } else { carried };
    let mut version: u64 = if first { 0 } else { count };
    let mut anchor = prior;
    for i in 0..CAP {
        let live = (i as u64) < span;
        let next = extend(anchor, tags[i], credits[i], debits[i]);
        anchor = if live { next } else { anchor };
        // No witness bit can skip a debit. Ignoring a credit only reduces funds.
        let mine = live & (tags[i] == hash(6, key, version as Field));
        let value = debits[i] ^ (hash(7, key, credits[i]) as u64);
        let add = if live { amounts[i] } else { 0 };
        assert((add == 0) | (commitment(me, salts[i], add) == credits[i]), "credit opening");
        balance = (balance - (if mine { value } else { 0 })) + add;
        version += if mine { 1 } else { 0 };
    }
    assert(prefix == anchor, "history mismatch");
    assert(last | (after == link(me, new_blind, balance, version)), "wrong continuation");
    assert(amount <= balance, "insufficient funds");
    let tag = hash(6, key, version as Field);
    assert(tag != 0);
    let coin = scalar(ephemeral);
    let r = fixed_base_scalar_mul(coin);
    let shared = shared_point(receiver_view, coin);
    let c = commitment(you, hash_point(10, shared), amount);
    let d = amount ^ (hash(7, key, c) as u64);
    let notice = amount ^ (hash_point(11, shared) as u64);
    if last {
        (tag, c, d, [r.x, r.y], notice)
    } else {
        // Do not publish any tag, debit, credit or notice before the last chunk.
        (0, 0, 0, [0, 0], 0)
    }
}
