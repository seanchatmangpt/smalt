use aoq_wire::{
    AoqPrefix, WireError, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS, PROFILE_EU_NATO_HYBRID,
};

fn sample_prefix(profile_id: u16) -> AoqPrefix {
    AoqPrefix {
        profile_id,
        flags: 0x0001,
        gleif_elf: *b"ABCD",
        payload_len: 64,
        lease_epoch: 1,
        frame_seq: 42,
        aead_iv: [0x11; 12],
        prefix_tag: [0x22; 16],
        slab_sha512: [0x33; 64],
        lease_nonce: [0x44; 32],
        label_binding: [0x55; 32],
    }
}

#[test]
fn red_witness_one_bit_flip_label_binding_produces_distinct_binding() {
    let original = sample_prefix(PROFILE_CNSA2_NSS);
    let mut buf = [0u8; AOQ_PREFIX_LEN];
    original.encode(&mut buf).expect("encode canonical prefix");

    for byte in 0xA0..0xC0 {
        for bit in 0..8 {
            let mut tampered = buf;
            tampered[byte] ^= 1u8 << bit;

            let decoded = AoqPrefix::decode(&tampered).expect("label_binding flip decodes");
            assert_ne!(
                decoded.label_binding,
                original.label_binding,
                "1-bit flip at byte 0x{byte:02X} bit {bit} must alter decoded label_binding"
            );
            assert_eq!(
                decoded.label_binding[byte - 0xA0],
                original.label_binding[byte - 0xA0] ^ (1u8 << bit),
                "flipped bit mismatch at byte 0x{byte:02X} bit {bit}"
            );
        }
    }
}

#[test]
fn profile_id_accepts_0014_and_0015_and_rejects_0016() {
    for &valid_profile in &[0x0014u16, 0x0015u16] {
        let prefix = sample_prefix(valid_profile);
        let mut buf = [0u8; AOQ_PREFIX_LEN];
        prefix.encode(&mut buf).expect("encode valid profile");
        let decoded = AoqPrefix::decode(&buf).expect("decode valid profile");
        assert_eq!(decoded, prefix);
        assert_eq!(decoded.profile_id, valid_profile);
    }
    assert_eq!(PROFILE_CNSA2_NSS, 0x0014);
    assert_eq!(PROFILE_EU_NATO_HYBRID, 0x0015);

    let base = sample_prefix(PROFILE_CNSA2_NSS);
    let mut buf = [0u8; AOQ_PREFIX_LEN];
    base.encode(&mut buf).expect("encode base prefix");
    buf[24..26].copy_from_slice(&0x0016u16.to_be_bytes());
    assert_eq!(AoqPrefix::decode(&buf), Err(WireError::BadProfile));

    let invalid = sample_prefix(0x0016);
    assert_eq!(invalid.encode(&mut buf), Err(WireError::BadProfile));
}

#[test]
fn red_witness_gleif_elf_boundary_rejects_lowercase_and_non_alnum() {
    let base = sample_prefix(PROFILE_CNSA2_NSS);
    let mut buf = [0u8; AOQ_PREFIX_LEN];
    base.encode(&mut buf).expect("encode base prefix");

    for offset in 0..4 {
        for &bad_byte in &[b'a', b'z', b'-', b'\0', 0x7F] {
            let mut tampered = buf;
            tampered[0x20 + offset] = bad_byte;
            assert_eq!(
                AoqPrefix::decode(&tampered),
                Err(WireError::BadGleifElf),
                "gleif_elf byte 0x{:02X} = 0x{bad_byte:02X} must fail closed",
                0x20 + offset
            );
        }
    }

    let mut invalid = base;
    invalid.gleif_elf = *b"ABcD";
    assert_eq!(invalid.encode(&mut buf), Err(WireError::BadGleifElf));
}
