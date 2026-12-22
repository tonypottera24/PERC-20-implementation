// Alternate mode.nr for a fresh registry. Zero consumes one version.
pub(crate) global CANCEL: bool = true;

#[test]
fn cancellation_uses_payment_tag() {
    let (cancel, _) = crate::tests::attempt(0, 1, 7, 100, 0, 0, 41);
    let (pay, _) = crate::tests::attempt(0, 1, 7, 100, 0, 50, 91);
    assert(cancel == pay);
}
