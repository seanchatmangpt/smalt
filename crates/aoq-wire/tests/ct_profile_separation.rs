use aoq_wire::{
    validate_header_ct, AoqPrefix, WireError, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS,
    PROFILE_EU_NATO_HYBRID,
};

const REFUSAL_HEADER_CT: u32 = 0xE812;
const PROFILE_OFFSET_START: usize = 24;
const PROFILE_OFFSET_END: usize = 26;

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
fn allowed_profiles_roundtrip_separately() {
    assert_eq!(PROFILE_CNSA2_NSS, 0x0014);
    assert_eq!(PROFILE_EU_NATO_HYBRID, 0x0015);
    assert_ne!(PROFILE_CNSA2_NSS, PROFILE_EU_NATO_HYBRID);

    let cnsa = sample_prefix(PROFILE_CNSA2_NSS);
    let mut cnsa_buf = [0u8; AOQ_PREFIX_LEN];
    cnsa.encode(&mut cnsa_buf)
        .expect("0x0014 must encode successfully");
    assert_eq!(
        &cnsa_buf[PROFILE_OFFSET_START..PROFILE_OFFSET_END],
        &0x0014u16.to_be_bytes()
    );
    assert_eq!(validate_header_ct(&cnsa_buf), 0);
    let cnsa_decoded =
        AoqPrefix::decode(&cnsa_buf).expect("0x0014 wire buffer must decode successfully");
    assert_eq!(cnsa_decoded, cnsa);
    assert_eq!(cnsa_decoded.profile_id, PROFILE_CNSA2_NSS);

    let eu_nato = sample_prefix(PROFILE_EU_NATO_HYBRID);
    let mut eu_nato_buf = [0u8; AOQ_PREFIX_LEN];
    eu_nato
        .encode(&mut eu_nato_buf)
        .expect("0x0015 must encode successfully");
    assert_eq!(
        &eu_nato_buf[PROFILE_OFFSET_START..PROFILE_OFFSET_END],
        &0x0015u16.to_be_bytes()
    );
    assert_eq!(validate_header_ct(&eu_nato_buf), 0);
    let eu_nato_decoded =
        AoqPrefix::decode(&eu_nato_buf).expect("0x0015 wire buffer must decode successfully");
    assert_eq!(eu_nato_decoded, eu_nato);
    assert_eq!(eu_nato_decoded.profile_id, PROFILE_EU_NATO_HYBRID);

    // Ensure the two profiles stay separated on the wire and in decoded structs.
    assert_ne!(cnsa_buf, eu_nato_buf);
    assert_ne!(cnsa_decoded.profile_id, eu_nato_decoded.profile_id);
}

#[test]
fn disallowed_profiles_rejected_by_encode_decode_and_ct_validator() {
    let disallowed_profiles: [u16; 4] = [0x0000, 0x0013, 0x0016, 0xFFFF];

    let mut base_buf = [0u8; AOQ_PREFIX_LEN];
    sample_prefix(PROFILE_CNSA2_NSS)
        .encode(&mut base_buf)
        .expect("base 0x0014 frame must encode");
    assert_eq!(validate_header_ct(&base_buf), 0);

    for bad_profile in disallowed_profiles {
        let mut out = [0u8; AOQ_PREFIX_LEN];
        assert_eq!(
            sample_prefix(bad_profile).encode(&mut out),
            Err(WireError::BadProfile),
            "encode must reject profile {bad_profile:#06x}"
        );

        let mut wire = base_buf;
        wire[PROFILE_OFFSET_START..PROFILE_OFFSET_END]
            .copy_from_slice(&bad_profile.to_be_bytes());

        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadProfile),
            "decode must reject profile {bad_profile:#06x}"
        );
        assert_eq!(
            validate_header_ct(&wire),
            REFUSAL_HEADER_CT,
            "validate_header_ct must return 0xE812 for profile {bad_profile:#06x}"
        );
    }
}

#[test]
fn ct_profile_ok_masks_allowed_and_disallowed_profiles() {
    assert_eq!(aoq_wire::ct_profile_ok(0x0014), u64::MAX);
    assert_eq!(aoq_wire::ct_profile_ok(0x0015), u64::MAX);

    for bad_profile in [0x0000u16, 0x0013, 0x0016, 0xFFFF] {
        assert_eq!(
            aoq_wire::ct_profile_ok(bad_profile),
            0,
            "ct_profile_ok must return 0 for profile {bad_profile:#06x}"
        );
    }
}

#[test]
fn red_witness_additional_excluded_profiles_and_cnsa2_purity() {
    let excluded_profiles: [u16; 7] = [
        0x0000, // zero/unspecified
        0x0001, // legacy/unknown low ID
        0x0012, // adjacent below 0x0013
        0x0017, // adjacent above 0x0016
        0x1400, // little-endian swap of 0x0014
        0x1500, // little-endian swap of 0x0015
        0xFFFF, // reserved max ID
    ];

    let mut cnsa_buf = [0u8; AOQ_PREFIX_LEN];
    sample_prefix(PROFILE_CNSA2_NSS)
        .encode(&mut cnsa_buf)
        .expect("base 0x0014 frame must encode");

    for bad_profile in excluded_profiles {
        let mut out = [0u8; AOQ_PREFIX_LEN];
        assert_eq!(
            sample_prefix(bad_profile).encode(&mut out),
            Err(WireError::BadProfile),
            "encode must fail closed for excluded profile {bad_profile:#06x}"
        );

        let mut wire = cnsa_buf;
        wire[PROFILE_OFFSET_START..PROFILE_OFFSET_END]
            .copy_from_slice(&bad_profile.to_be_bytes());
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadProfile),
            "decode must fail closed for excluded profile {bad_profile:#06x}"
        );
        assert_eq!(
            validate_header_ct(&wire),
            REFUSAL_HEADER_CT,
            "validate_header_ct must return 0xE812 for excluded profile {bad_profile:#06x}"
        );
        assert_eq!(
            aoq_wire::ct_profile_ok(bad_profile),
            0,
            "ct_profile_ok must return 0 for excluded profile {bad_profile:#06x}"
        );
    }

    // CNSA 2.0 0x0014 purity: 0x0015 is a distinct valid wire profile and must never match 0x0014.
    let mut hybrid_buf = [0u8; AOQ_PREFIX_LEN];
    sample_prefix(PROFILE_EU_NATO_HYBRID)
        .encode(&mut hybrid_buf)
        .expect("0x0015 frame must encode as a distinct wire profile");
    let hybrid_decoded =
        AoqPrefix::decode(&hybrid_buf).expect("0x0015 frame must decode cleanly");
    assert_eq!(validate_header_ct(&hybrid_buf), 0);
    assert_ne!(
        hybrid_decoded.profile_id, PROFILE_CNSA2_NSS,
        "0x0015 must not be accepted as CNSA 2.0 0x0014"
    );
    assert_ne!(
        &hybrid_buf[PROFILE_OFFSET_START..PROFILE_OFFSET_END],
        &PROFILE_CNSA2_NSS.to_be_bytes(),
        "0x0015 wire tag must remain distinct from 0x0014"
    );
}

#[test]
fn ct_flags_ok_matches_header_decoder() {
    const FLAGS_OFFSET_START: usize = 26;
    const FLAGS_OFFSET_END: usize = 28;

    let mut base_buf = [0u8; AOQ_PREFIX_LEN];
    sample_prefix(PROFILE_CNSA2_NSS)
        .encode(&mut base_buf)
        .expect("base 0x0014 frame must encode");

    for flags in [0x0000u16, 0x0001, 0x000F, 0x0010, 0x8000, 0xFFFF] {
        let mut wire = base_buf;
        wire[FLAGS_OFFSET_START..FLAGS_OFFSET_END].copy_from_slice(&flags.to_be_bytes());

        let ct_mask = aoq_wire::ct_flags_ok(flags);
        match AoqPrefix::decode(&wire) {
            Ok(decoded) => {
                assert_eq!(decoded.flags, flags);
                assert_eq!(
                    ct_mask,
                    u64::MAX,
                    "ct_flags_ok must return u64::MAX when AoqPrefix::decode accepts flags {flags:#06x}"
                );
                assert_eq!(validate_header_ct(&wire), 0);
            }
            Err(WireError::UnknownFlags) => {
                assert_eq!(
                    ct_mask, 0,
                    "ct_flags_ok must return 0 when AoqPrefix::decode rejects flags {flags:#06x}"
                );
                assert_eq!(validate_header_ct(&wire), REFUSAL_HEADER_CT);
            }
            Err(other) => panic!("unexpected decode error for flags {flags:#06x}: {other:?}"),
        }
    }
}

#[test]
fn ct_payload_len_ok_matches_header_decoder() {
    const PAYLOAD_LEN_OFFSET_START: usize = 28;
    const PAYLOAD_LEN_OFFSET_END: usize = 32;

    let mut base_buf = [0u8; AOQ_PREFIX_LEN];
    sample_prefix(PROFILE_CNSA2_NSS)
        .encode(&mut base_buf)
        .expect("base 0x0014 frame must encode");

    for payload_len in [0u32, 64, 65_536, 65_537, u32::MAX] {
        let mut wire = base_buf;
        wire[PAYLOAD_LEN_OFFSET_START..PAYLOAD_LEN_OFFSET_END]
            .copy_from_slice(&payload_len.to_be_bytes());

        let ct_mask = aoq_wire::ct_payload_len_ok(payload_len);
        match AoqPrefix::decode(&wire) {
            Ok(decoded) => {
                assert_eq!(decoded.payload_len, payload_len);
                assert_eq!(
                    ct_mask,
                    u64::MAX,
                    "ct_payload_len_ok must return u64::MAX when AoqPrefix::decode accepts payload_len {payload_len}"
                );
                assert_eq!(validate_header_ct(&wire), 0);
            }
            Err(WireError::PayloadTooLarge) => {
                assert_eq!(
                    ct_mask, 0,
                    "ct_payload_len_ok must return 0 when AoqPrefix::decode rejects payload_len {payload_len}"
                );
                assert_eq!(validate_header_ct(&wire), REFUSAL_HEADER_CT);
            }
            Err(other) => {
                panic!("unexpected decode error for payload_len {payload_len}: {other:?}")
            }
        }
    }
}

#[test]
fn ct_calver_ok_matches_header_decoder() {
    const CALVER_OFFSET_START: usize = 4;
    const CALVER_OFFSET_END: usize = 8;

    let mut base_buf = [0u8; AOQ_PREFIX_LEN];
    sample_prefix(PROFILE_CNSA2_NSS)
        .encode(&mut base_buf)
        .expect("base 0x0014 frame must encode");

    for calver in [
        0x2612_2100u32,
        0x0000_0000,
        0x2612_2000,
        0x2612_2101,
        0xFFFF_FFFF,
    ] {
        let mut wire = base_buf;
        wire[CALVER_OFFSET_START..CALVER_OFFSET_END].copy_from_slice(&calver.to_be_bytes());

        let ct_mask = aoq_wire::ct_calver_ok(calver);
        match AoqPrefix::decode(&wire) {
            Ok(_) => {
                assert_eq!(
                    ct_mask,
                    u64::MAX,
                    "ct_calver_ok must return u64::MAX when AoqPrefix::decode accepts calver {calver:#010x}"
                );
                assert_eq!(validate_header_ct(&wire), 0);
            }
            Err(WireError::BadCalver) => {
                assert_eq!(
                    ct_mask, 0,
                    "ct_calver_ok must return 0 when AoqPrefix::decode rejects calver {calver:#010x}"
                );
                assert_eq!(validate_header_ct(&wire), REFUSAL_HEADER_CT);
            }
            Err(other) => {
                panic!("unexpected decode error for calver {calver:#010x}: {other:?}")
            }
        }
    }
}

#[test]
fn ct_magic_ok_matches_header_decoder() {
    const MAGIC_OFFSET_START: usize = 0;
    const MAGIC_OFFSET_END: usize = 4;

    let mut base_buf = [0u8; AOQ_PREFIX_LEN];
    sample_prefix(PROFILE_CNSA2_NSS)
        .encode(&mut base_buf)
        .expect("base 0x0014 frame must encode");

    for magic in [*b"AOQ\0", *b"AOQ1", *b"aoq\0", *b"\0\0\0\0", *b"XXXX"] {
        let mut wire = base_buf;
        wire[MAGIC_OFFSET_START..MAGIC_OFFSET_END].copy_from_slice(&magic);

        let ct_mask = aoq_wire::ct_magic_ok(magic);
        match AoqPrefix::decode(&wire) {
            Ok(_) => {
                assert_eq!(
                    ct_mask,
                    u64::MAX,
                    "ct_magic_ok must return u64::MAX when AoqPrefix::decode accepts magic {magic:?}"
                );
                assert_eq!(validate_header_ct(&wire), 0);
            }
            Err(WireError::BadMagic) => {
                assert_eq!(
                    ct_mask, 0,
                    "ct_magic_ok must return 0 when AoqPrefix::decode rejects magic {magic:?}"
                );
                assert_eq!(validate_header_ct(&wire), REFUSAL_HEADER_CT);
            }
            Err(other) => {
                panic!("unexpected decode error for magic {magic:?}: {other:?}")
            }
        }
    }
}

#[test]
fn ct_gleif_elf_ok_matches_header_decoder() {
    const GLEIF_ELF_OFFSET_START: usize = 32;
    const GLEIF_ELF_OFFSET_END: usize = 36;

    let mut base_buf = [0u8; AOQ_PREFIX_LEN];
    sample_prefix(PROFILE_CNSA2_NSS)
        .encode(&mut base_buf)
        .expect("base 0x0014 frame must encode");

    for elf in [*b"ABCD", *b"0Z9A", *b"abcd", *b"AB-D", *b"\0\0\0\0"] {
        let mut wire = base_buf;
        wire[GLEIF_ELF_OFFSET_START..GLEIF_ELF_OFFSET_END].copy_from_slice(&elf);

        let ct_mask = aoq_wire::ct_gleif_elf_ok(elf);
        match AoqPrefix::decode(&wire) {
            Ok(decoded) => {
                assert_eq!(decoded.gleif_elf, elf);
                assert_eq!(
                    ct_mask,
                    u64::MAX,
                    "ct_gleif_elf_ok must return u64::MAX when AoqPrefix::decode accepts gleif_elf {elf:?}"
                );
                assert_eq!(validate_header_ct(&wire), 0);
            }
            Err(WireError::BadGleifElf) => {
                assert_eq!(
                    ct_mask, 0,
                    "ct_gleif_elf_ok must return 0 when AoqPrefix::decode rejects gleif_elf {elf:?}"
                );
                assert_eq!(validate_header_ct(&wire), REFUSAL_HEADER_CT);
            }
            Err(other) => {
                panic!("unexpected decode error for gleif_elf {elf:?}: {other:?}")
            }
        }
    }
}
