use crate::{CANDIDATE_COUNT, context_digest, encrypt, main, point, scalar_from_u64};
use std::embedded_curve_ops::fixed_base_scalar_mul;

struct Fixture {
    sender: Field,
    snapshot: u64,
    sender_secret: u64,
    amount: u64,
    bound: u64,
    bound_randomness: u64,
    recipient: u32,
    candidates: [Field; CANDIDATE_COUNT],
    secrets: [u64; CANDIDATE_COUNT],
    debit_randomness: u64,
    credit_randomness: [u64; CANDIDATE_COUNT],
}

fn first() -> Fixture {
    Fixture {
        sender: 0x1111,
        snapshot: 0,
        sender_secret: 7,
        amount: 40,
        bound: 100,
        bound_randomness: 13,
        recipient: 0,
        candidates: [0x2222, 0x3333, 0x4444, 0x5555],
        secrets: [17, 23, 29, 31],
        debit_randomness: 37,
        credit_randomness: [41, 43, 47, 53],
    }
}

fn last() -> Fixture {
    let mut fixture = first();
    fixture.recipient = 3;
    fixture.debit_randomness = 71;
    fixture.credit_randomness = [73, 79, 83, 89];
    fixture
}

fn forward() -> Fixture {
    Fixture {
        sender: 0x2222,
        snapshot: 1,
        sender_secret: 17,
        amount: 5,
        bound: 40,
        bound_randomness: 41,
        recipient: 0,
        candidates: [0x1111, 0x3333, 0x4444, 0x5555],
        secrets: [7, 23, 29, 31],
        debit_randomness: 97,
        credit_randomness: [101, 103, 107, 109],
    }
}

fn payload(
    fixture: Fixture,
    encoded_recipient: u32,
    ) -> ([Field; 2], [Field; 4], [Field; 4], [[Field; 2]; CANDIDATE_COUNT], [[Field; 4]; CANDIDATE_COUNT]) {
    let sender = fixed_base_scalar_mul(scalar_from_u64(fixture.sender_secret));
    let debit = encrypt(
        fixture.amount,
        scalar_from_u64(fixture.debit_randomness),
        sender,
    );
    let bound = encrypt(
        fixture.bound,
        scalar_from_u64(fixture.bound_randomness),
        sender,
    );
    let mut candidate_keys = [[0; 2]; CANDIDATE_COUNT];
    let mut credits = [[0; 4]; CANDIDATE_COUNT];
    for i in 0..CANDIDATE_COUNT {
        let key = fixed_base_scalar_mul(scalar_from_u64(fixture.secrets[i]));
        candidate_keys[i] = [key.x, key.y];
        credits[i] = encrypt(
            if encoded_recipient == i {
                fixture.amount
            } else {
                0
            },
            scalar_from_u64(fixture.credit_randomness[i]),
            point(candidate_keys[i]),
        );
    }
    ([sender.x, sender.y], debit, bound, candidate_keys, credits)
}

fn check_fixture(fixture: Fixture, encoded_recipient: u32) {
    check_credits(fixture, payload(fixture, encoded_recipient).4);
}

fn check_credits(fixture: Fixture, credits: [[Field; 4]; CANDIDATE_COUNT]) {
    let (key, debit, bound, keys, _) = payload(fixture, fixture.recipient);
    main(
        31337,
        0x1234,
        fixture.sender,
        0,
        fixture.snapshot,
        key,
        debit,
        bound,
        fixture.candidates,
        keys,
        credits,
        [fixture.sender_secret as Field, 0],
        fixture.recipient,
        fixture.amount,
        fixture.bound,
        [fixture.debit_randomness as Field, 0],
        fixture.credit_randomness.map(|r| [r as Field, 0]),
        context_digest(
            31337,
            0x1234,
            fixture.sender,
            0,
            fixture.snapshot,
            fixture.candidates,
        ),
    );
}

// These fixtures intentionally use public test keys and small, deterministic randomness.
fn print_fixture(fixture: Fixture) {
    let (key, debit, bound, keys, credits) = payload(fixture, fixture.recipient);
    println(31337);
    println(0x1234);
    println(fixture.sender);
    println(0);
    println(fixture.snapshot);
    for i in 0..2 {
        println(key[i]);
    }
    for i in 0..4 {
        println(debit[i]);
    }
    for i in 0..4 {
        println(bound[i]);
    }
    for i in 0..CANDIDATE_COUNT {
        println(fixture.candidates[i]);
    }
    for i in 0..CANDIDATE_COUNT {
        for j in 0..2 {
            println(keys[i][j]);
        }
    }
    for i in 0..CANDIDATE_COUNT {
        for j in 0..4 {
            println(credits[i][j]);
        }
    }
    println(fixture.sender_secret);
    println(0);
    println(fixture.recipient);
    println(fixture.amount);
    println(fixture.bound);
    println(fixture.debit_randomness);
    println(0);
    for i in 0..CANDIDATE_COUNT {
        println(fixture.credit_randomness[i]);
        println(0);
    }
    println(
        context_digest(
            31337,
            0x1234,
            fixture.sender,
            0,
            fixture.snapshot,
            fixture.candidates,
        ),
    );
}

#[test]
fn emits_first_fixture() {
    println("fixture:first");
    print_fixture(first());
}

#[test]
fn emits_last_fixture() {
    println("fixture:last");
    print_fixture(last());
}

#[test]
fn emits_forward_fixture() {
    println("fixture:forward");
    print_fixture(forward());
}

#[test]
fn accepts_each_recipient_position() {
    for index in 0..CANDIDATE_COUNT {
        let mut fixture = first();
        fixture.recipient = index;
        check_fixture(fixture, index);
    }
    check_fixture(forward(), 0);
}

#[test(should_fail_with = "wrong candidate credit")]
fn rejects_misdirected_credits() {
    check_fixture(first(), 3);
}

#[test(should_fail_with = "wrong candidate credit")]
fn rejects_no_recipient_credit() {
    check_fixture(first(), CANDIDATE_COUNT);
}

#[test(should_fail_with = "recipient index outside candidate set")]
fn rejects_invalid_recipient() {
    let mut fixture = first();
    fixture.recipient = CANDIDATE_COUNT;
    check_fixture(fixture, CANDIDATE_COUNT);
}

#[test(should_fail_with = "amount exceeds bound")]
fn rejects_overdraw() {
    let mut fixture = first();
    fixture.amount = 101;
    check_fixture(fixture, 0);
}

#[test(should_fail_with = "wrong candidate credit")]
fn rejects_second_nonzero_credit() {
    let fixture = first();
    let mut credits = payload(fixture, 0).4;
    credits[1] = payload(fixture, 1).4[1];
    check_credits(fixture, credits);
}
