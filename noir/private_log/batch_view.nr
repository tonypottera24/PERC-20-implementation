// Local wallet arithmetic only. No proof is issued for these helper calls.
fn main(secrets: [Point; BATCH], points: [Point; BATCH], enroll: bool) {
    for i in 0..BATCH {
        let s = scalar(secrets[i]);
        let q = if enroll {
            let p = fixed_base_scalar_mul(s);
            [p.x, p.y]
        } else {
            shared_point(points[i], s)
        };
        println(q[0]);
        println(q[1]);
    }
}
