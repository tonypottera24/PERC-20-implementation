    assert(after == 0);
    let family: [Field; 115] = STEP_KEY;
    let family_hash: Field = STEP_HASH;
    predecessor(chain, pool, registry, start, prior, before, family, verify_key, family_hash, proof);
    SEGMENT_CALL
