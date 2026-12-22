// Separate wallet entry point for enrollment and scanning finalized packets.
fn main(secret: Point, point: Point, enroll: bool) {
    let s = scalar(secret);
    let q = if enroll {
        let p = fixed_base_scalar_mul(s);
        [p.x, p.y]
    } else {
        shared_point(point, s)
    };
    println(q[0]);
    println(q[1]);
}
