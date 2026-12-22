// Default verifier only accepts positive payments.
pub(crate) global CANCEL: bool = false;

#[test(should_fail_with = "invalid amount")]
fn rejects_zero_transfer() {
    let _ = crate::tests::attempt(0, 1, 7, 100, 0, 0, 41);
}
