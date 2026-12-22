// Family is the full step VK and its backend hash. The finalizer fixes both
// as constants. Each step requires its predecessor to carry this same family,
// except at the one-stride boundary where we require the pinned base proof.
fn predecessor(
    chain: u64, pool: Field, registry: Field, start: u64, prior: Field, before: Field,
    family: [Field; 115], verify_key: [Field; 115], family_hash: Field, proof: [Field; 458],
) {
    assert(start >= CAP as u64);
    let base: [Field; 115] = BASE_KEY;
    let base_hash: Field = BASE_HASH;
    let first = start == CAP as u64;
    let mut pi = [0; 122];
    pi[0] = chain as Field;
    pi[1] = pool;
    pi[2] = registry;
    pi[3] = start as Field;
    pi[4] = prior;
    pi[5] = before;
    for i in 0..115 {
        pi[6 + i] = if first { 0 } else { family[i] };
    }
    pi[121] = if first { 0 } else { family_hash };
    assert(verify_key == if first { base } else { family });
    let key_hash = if first { base_hash } else { family_hash };
    std::verify_proof_with_type(verify_key, proof, pi, key_hash, 6);
}
