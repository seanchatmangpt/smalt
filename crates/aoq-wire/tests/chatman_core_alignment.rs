use aoq_wire::{
    AOQ_CALVER_BCD, AOQ_MAX_PAYLOAD, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS, PROFILE_EU_NATO_HYBRID,
};

#[test]
fn chatman_core_wire_constants_alignment() {
    assert_eq!(AOQ_PREFIX_LEN, 192);
    assert_eq!(AOQ_CALVER_BCD, 0x2612_2100);
    assert_eq!(PROFILE_CNSA2_NSS, 0x0014);
    assert_eq!(PROFILE_EU_NATO_HYBRID, 0x0015);
    assert_eq!(AOQ_MAX_PAYLOAD, 65_536);
}
