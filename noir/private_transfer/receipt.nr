// Local wallet entry point. The driver reuses the payment circuit's
// point, scalar and opening functions. No wallet proof is submitted.
fn main(
    secret: Key,
    key: Key,
    delta: Pair,
    live: Pair,
    debit: bool,
    value: u64,
    balance: u64,
    version: u64,
) {
    let sk = valid_scalar(secret);
    let pk = fixed_base_scalar_mul(sk);
    assert(key == [pk.x, pk.y], "wrong account");
    let r = point([delta[0], delta[1]]);
    let s = point([delta[2], delta[3]]);
    let dr = if debit { negate(r) } else { r };
    let ds = if debit { negate(s) } else { s };
    assert(opens(dr, ds, sk, value), "wrong amount");
    assert(
        opens(point([delta[4], delta[5]]), point([delta[6], delta[7]]), sk, debit as u64),
        "wrong counter change",
    );
    assert(opens(point([live[0], live[1]]), point([live[2], live[3]]), sk, balance), "wrong balance");
    assert(opens(point([live[4], live[5]]), point([live[6], live[7]]), sk, version), "wrong version");
}
