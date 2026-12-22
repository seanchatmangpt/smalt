//! PCCFv2 768-byte conservation and alignment invariants.

#[test]
fn pccf_768_sum_and_alignment() {
    let payload: usize = 704;
    let trailer: usize = 64;
    let total: usize = payload + trailer;

    assert_eq!(total, 768);
    assert_eq!(total % 64, 0);
    assert_eq!(total % 128, 0);
}

#[test]
fn frame_4800_alignment() {
    let frame: usize = 4800;

    assert_eq!(frame % 64, 0);
    assert_eq!(frame % 128, 64);
}
