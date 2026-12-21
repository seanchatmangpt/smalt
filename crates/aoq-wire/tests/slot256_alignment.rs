use aoq_wire::AOQ_PREFIX_LEN;

#[test]
fn aoq_prefix_and_slot256_alignment() {
    assert_eq!(AOQ_PREFIX_LEN, 192);
    assert_eq!(AOQ_PREFIX_LEN % 64, 0);
    assert_eq!(AOQ_PREFIX_LEN % 128, 64);
    assert_eq!(256 % 128, 0);
    assert_eq!(768 % 128, 0);
}
