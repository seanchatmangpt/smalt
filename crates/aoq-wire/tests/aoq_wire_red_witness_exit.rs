use aoq_wire::{
    AoqPrefix, WireError, AOQ_MAX_PAYLOAD, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS,
    PROFILE_EU_NATO_HYBRID,
};

fn canonical_prefix(payload_len: u32) -> [u8; AOQ_PREFIX_LEN] {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"ABCD",
        payload_len,
        lease_epoch: 1,
        frame_seq: 42,
        aead_iv: [0x11; 12],
        prefix_tag: [0x22; 16],
        slab_sha512: [0x33; 64],
        lease_nonce: [0x44; 32],
        label_binding: [0x55; 32],
    };
    let mut buf = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut buf).expect("encode canonical prefix");
    assert_eq!(AoqPrefix::decode(&buf), Ok(prefix));
    buf
}

#[test]
fn red_witness_one_bit_flip_magic_refused() {
    let buf = canonical_prefix(64);
    for byte in 0..4 {
        for bit in 0..8 {
            let mut bad = buf;
            bad[byte] ^= 1u8 << bit;
            assert_eq!(
                AoqPrefix::decode(&bad),
                Err(WireError::BadMagic),
                "magic flip at byte {byte} bit {bit} must fail"
            );
        }
    }
}

#[test]
fn red_witness_one_bit_flip_calver_refused() {
    let buf = canonical_prefix(64);
    for byte in 4..8 {
        for bit in 0..8 {
            let mut bad = buf;
            bad[byte] ^= 1u8 << bit;
            assert_eq!(
                AoqPrefix::decode(&bad),
                Err(WireError::BadCalver),
                "calver flip at byte {byte} bit {bit} must fail"
            );
        }
    }
}

#[test]
fn red_witness_one_bit_flip_profile_id_refused() {
    let buf = canonical_prefix(64);
    for byte in 24..26 {
        for bit in 0..8 {
            let mut bad = buf;
            bad[byte] ^= 1u8 << bit;
            let flipped = u16::from_be_bytes([bad[24], bad[25]]);
            if flipped == PROFILE_EU_NATO_HYBRID {
                assert_eq!(AoqPrefix::decode(&bad).unwrap().profile_id, PROFILE_EU_NATO_HYBRID);
            } else {
                assert_eq!(
                    AoqPrefix::decode(&bad),
                    Err(WireError::BadProfile),
                    "profile_id flip at byte {byte} bit {bit} (0x{flipped:04X}) must fail"
                );
            }
        }
    }
}

#[test]
fn red_witness_one_bit_flip_reserved_flags_refused() {
    let buf = canonical_prefix(64);
    // Byte 26 holds bits 15..8 (all reserved); byte 27 holds bits 7..4 (reserved) and 3..0 (known).
    for bit in 0..8 {
        let mut bad = buf;
        bad[26] ^= 1u8 << bit;
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::UnknownFlags),
            "reserved flag flip at byte 26 bit {bit} must fail"
        );
    }
    for bit in 4..8 {
        let mut bad = buf;
        bad[27] ^= 1u8 << bit;
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::UnknownFlags),
            "reserved flag flip at byte 27 bit {bit} must fail"
        );
    }
}

#[test]
fn red_witness_one_bit_flip_payload_len_refused() {
    // At the exact max boundary (65_536 = 0x0001_0000), every 1-bit flip except
    // clearing bit 0 of byte 29 yields a value strictly greater than AOQ_MAX_PAYLOAD.
    let buf = canonical_prefix(AOQ_MAX_PAYLOAD as u32);
    let mut refused = 0usize;
    for byte in 28..32 {
        for bit in 0..8 {
            let mut bad = buf;
            bad[byte] ^= 1u8 << bit;
            let val = u32::from_be_bytes([bad[28], bad[29], bad[30], bad[31]]) as usize;
            if val > AOQ_MAX_PAYLOAD {
                assert_eq!(
                    AoqPrefix::decode(&bad),
                    Err(WireError::PayloadTooLarge),
                    "payload_len flip at byte {byte} bit {bit} ({val}) must fail"
                );
                refused += 1;
            }
        }
    }
    assert_eq!(refused, 31);
}

#[test]
fn red_witness_one_bit_flip_gleif_elf_refused() {
    let buf = canonical_prefix(64);
    let mut refused = 0usize;
    for byte in 32..36 {
        for bit in 0..8 {
            let mut bad = buf;
            bad[byte] ^= 1u8 << bit;
            let ch = bad[byte];
            if !(ch.is_ascii_uppercase() || ch.is_ascii_digit()) {
                assert_eq!(
                    AoqPrefix::decode(&bad),
                    Err(WireError::BadGleifElf),
                    "gleif_elf flip at byte {byte} bit {bit} (0x{ch:02X}) must fail"
                );
                refused += 1;
            }
        }
    }
    assert!(refused > 0, "expected at least one refused gleif_elf 1-bit flip");
}

#[test]
fn red_witness_lowercase_gleif_elf_ct_refused() {
    let buf = canonical_prefix(64);
    assert_eq!(aoq_wire::validate_header_ct(&buf), 0);
    for byte in 32..36 {
        let mut bad = buf;
        bad[byte] = b'a';
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::BadGleifElf),
            "lowercase gleif_elf at byte {byte} must fail decode"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&bad),
            0xE812,
            "lowercase gleif_elf at byte {byte} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_oversize_payload_ct_refused() {
    let buf = canonical_prefix(AOQ_MAX_PAYLOAD as u32);
    assert_eq!(aoq_wire::validate_header_ct(&buf), 0);
    for payload_len in [65_537u32, u32::MAX] {
        let mut bad = buf;
        bad[28..32].copy_from_slice(&payload_len.to_be_bytes());
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::PayloadTooLarge),
            "oversize payload_len {payload_len} must fail decode"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&bad),
            0xE812,
            "oversize payload_len {payload_len} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_bad_profile_ct_refused() {
    let buf = canonical_prefix(64);
    assert_eq!(aoq_wire::validate_header_ct(&buf), 0);
    for profile_id in [0x0000u16, 0x0013, 0x0016, 0xFFFF] {
        let mut bad = buf;
        bad[24..26].copy_from_slice(&profile_id.to_be_bytes());
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::BadProfile),
            "bad profile_id 0x{profile_id:04X} must fail decode"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&bad),
            0xE812,
            "bad profile_id 0x{profile_id:04X} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_unknown_flags_ct_refused() {
    let buf = canonical_prefix(64);
    assert_eq!(aoq_wire::validate_header_ct(&buf), 0);
    for flags in [0x0010u16, 0x0020, 0x8000, 0xFFFF] {
        let mut bad = buf;
        bad[26..28].copy_from_slice(&flags.to_be_bytes());
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::UnknownFlags),
            "unknown flags 0x{flags:04X} must fail decode"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&bad),
            0xE812,
            "unknown flags 0x{flags:04X} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_bad_calver_ct_refused() {
    let buf = canonical_prefix(64);
    assert_eq!(aoq_wire::validate_header_ct(&buf), 0);
    for calver in [0x0000_0000u32, 0x2612_2000, 0x2612_2101, 0xFFFF_FFFF] {
        let mut bad = buf;
        bad[4..8].copy_from_slice(&calver.to_be_bytes());
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::BadCalver),
            "bad calver 0x{calver:08X} must fail decode"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&bad),
            0xE812,
            "bad calver 0x{calver:08X} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_bad_magic_ct_refused() {
    let buf = canonical_prefix(64);
    assert_eq!(aoq_wire::validate_header_ct(&buf), 0);
    for magic in [*b"AOQ1", *b"aoq\0", *b"\0\0\0\0", *b"XXXX"] {
        let mut bad = buf;
        bad[0..4].copy_from_slice(&magic);
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::BadMagic),
            "bad magic {magic:?} must fail decode"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&bad),
            0xE812,
            "bad magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_all_7_ct_preds_agree_on_valid_prefix() {
    let buf = canonical_prefix(64);
    assert_eq!(aoq_wire::validate_header_ct(&buf), 0);
    assert_eq!(
        aoq_wire::ct_magic_ok([buf[0], buf[1], buf[2], buf[3]]),
        u64::MAX
    );
    assert_eq!(
        aoq_wire::ct_calver_ok(u32::from_be_bytes([buf[4], buf[5], buf[6], buf[7]])),
        u64::MAX
    );
    assert_eq!(
        aoq_wire::ct_profile_ok(u16::from_be_bytes([buf[24], buf[25]])),
        u64::MAX
    );
    assert_eq!(
        aoq_wire::ct_flags_ok(u16::from_be_bytes([buf[26], buf[27]])),
        u64::MAX
    );
    assert_eq!(
        aoq_wire::ct_payload_len_ok(u32::from_be_bytes([buf[28], buf[29], buf[30], buf[31]])),
        u64::MAX
    );
    assert_eq!(
        aoq_wire::ct_gleif_elf_ok([buf[32], buf[33], buf[34], buf[35]]),
        u64::MAX
    );
}

#[test]
fn red_witness_all_7_ct_preds_fail_on_corrupted_prefix() {
    let buf = canonical_prefix(64);
    assert_eq!(aoq_wire::validate_header_ct(&buf), 0);

    // 1. magic
    let mut bad = buf;
    bad[0] ^= 0x01;
    assert_eq!(
        aoq_wire::ct_magic_ok([bad[0], bad[1], bad[2], bad[3]]),
        0
    );
    assert_eq!(aoq_wire::validate_header_ct(&bad), 0xE812);

    // 2. calver
    let mut bad = buf;
    bad[7] ^= 0x01;
    assert_eq!(
        aoq_wire::ct_calver_ok(u32::from_be_bytes([bad[4], bad[5], bad[6], bad[7]])),
        0
    );
    assert_eq!(aoq_wire::validate_header_ct(&bad), 0xE812);

    // 3. profile (0x0014 -> 0x0016, neither allowed profile)
    let mut bad = buf;
    bad[25] ^= 0x02;
    assert_eq!(
        aoq_wire::ct_profile_ok(u16::from_be_bytes([bad[24], bad[25]])),
        0
    );
    assert_eq!(aoq_wire::validate_header_ct(&bad), 0xE812);

    // 4. flags (sets reserved bit 8)
    let mut bad = buf;
    bad[26] ^= 0x01;
    assert_eq!(
        aoq_wire::ct_flags_ok(u16::from_be_bytes([bad[26], bad[27]])),
        0
    );
    assert_eq!(aoq_wire::validate_header_ct(&bad), 0xE812);

    // 5. payload_len (exceeds AOQ_MAX_PAYLOAD = 65_536)
    let mut bad = buf;
    bad[28] ^= 0x01;
    assert_eq!(
        aoq_wire::ct_payload_len_ok(u32::from_be_bytes([bad[28], bad[29], bad[30], bad[31]])),
        0
    );
    assert_eq!(aoq_wire::validate_header_ct(&bad), 0xE812);

    // 6. gleif_elf ('A' -> 'a', outside [A-Z0-9])
    let mut bad = buf;
    bad[32] ^= 0x20;
    assert_eq!(
        aoq_wire::ct_gleif_elf_ok([bad[32], bad[33], bad[34], bad[35]]),
        0
    );
    assert_eq!(aoq_wire::validate_header_ct(&bad), 0xE812);
}

#[test]
fn red_witness_prefix_truncated_rejected() {
    assert_eq!(
        AoqPrefix::decode(&[]),
        Err(WireError::Truncated),
        "empty slice must fail decode with Truncated"
    );
    assert_eq!(
        AoqPrefix::decode(&[0u8; 191]),
        Err(WireError::Truncated),
        "191-byte slice must fail decode with Truncated"
    );
}

#[test]
fn red_witness_prefix_193_bytes_too_long() {
    // AoqPrefix::decode checks `bytes.len() < AOQ_PREFIX_LEN` (192), so slices >= 192 bytes
    // pass the length check and fail on the magic check (`bytes[0..4] != AOQ_MAGIC`).
    assert_eq!(
        AoqPrefix::decode(&[0u8; 193]),
        Err(WireError::BadMagic),
        "193-byte zeroed slice must pass len >= 192 check and fail decode with BadMagic"
    );
}

#[test]
fn red_witness_prefix_len_191_never_panics_and_truncates() {
    let buf = canonical_prefix(64);
    for len in 0..192 {
        assert_eq!(
            AoqPrefix::decode(&buf[..len]),
            Err(WireError::Truncated),
            "truncated prefix of length {len} must fail decode with Truncated"
        );
    }
}

#[test]
fn red_witness_bad_magic_each_byte_refused() {
    let buf = canonical_prefix(64);
    for byte in 0..4 {
        let mut bad = buf;
        bad[byte] ^= 0x01;
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::BadMagic),
            "magic mutation at byte {byte} must fail decode with BadMagic"
        );
    }
}

#[test]
fn red_witness_bad_calver_each_byte_refused() {
    let buf = canonical_prefix(64);
    for byte in 4..8 {
        let mut bad = buf;
        bad[byte] ^= 0x01;
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::BadCalver),
            "calver mutation at byte {byte} must fail decode with BadCalver"
        );
    }
}

#[test]
fn red_witness_bad_profile_each_byte_refused() {
    let buf = canonical_prefix(64);
    for byte in 24..26 {
        let mut bad = buf;
        bad[byte] ^= 0x02;
        assert_eq!(
            AoqPrefix::decode(&bad),
            Err(WireError::BadProfile),
            "profile_id mutation at byte {byte} must fail decode with BadProfile"
        );
    }
}

#[test]
fn red_witness_bad_gleif_elf_each_byte_refused() {
    let buf = canonical_prefix(64);
    for byte in 32..36 {
        for invalid in [0x00u8, b'/', b':', b'@', b'[', b'`', b'{', 0xFF] {
            let mut bad = buf;
            bad[byte] = invalid;
            assert_eq!(
                AoqPrefix::decode(&bad),
                Err(WireError::BadGleifElf),
                "gleif_elf invalid byte 0x{invalid:02X} at offset {byte} must fail decode with BadGleifElf"
            );
        }
    }
}

#[test]
fn red_witness_bad_flags_each_byte_refused() {
    let buf = canonical_prefix(64);
    for byte in 26..28 {
        let reserved_mask = if byte == 26 { 0xFFu8 } else { 0xF0u8 };
        for bit in 0..8 {
            let mask = 1u8 << bit;
            if reserved_mask & mask == 0 {
                continue;
            }
            for base_known in [0x00u8, 0x0Fu8] {
                let mut bad = buf;
                bad[26] = 0x00;
                bad[27] = base_known;
                bad[byte] |= mask;
                assert_eq!(
                    AoqPrefix::decode(&bad),
                    Err(WireError::UnknownFlags),
                    "reserved flag bit 0x{mask:02X} at byte {byte} (known=0x{base_known:02X}) must fail decode with UnknownFlags"
                );
            }
        }
    }
}

#[test]
fn red_witness_payload_len_over_max_each_byte_refused() {
    let buf = canonical_prefix(AOQ_MAX_PAYLOAD as u32);
    for byte in 28..32 {
        for val in [0x02u8, 0x80, 0xFF] {
            let mut bad = buf;
            bad[byte] |= val;
            let payload_len = u32::from_be_bytes([bad[28], bad[29], bad[30], bad[31]]);
            assert!(
                payload_len > AOQ_MAX_PAYLOAD as u32,
                "expected payload_len {payload_len} > {AOQ_MAX_PAYLOAD} at byte {byte}"
            );
            assert_eq!(
                AoqPrefix::decode(&bad),
                Err(WireError::PayloadTooLarge),
                "payload_len mutation 0x{val:02X} at byte {byte} ({payload_len}) must fail decode with PayloadTooLarge"
            );
        }
    }
}

#[test]
fn red_witness_zero_payload_round_trips_and_max_plus_one_refused() {
    let zero = canonical_prefix(0);
    let decoded = AoqPrefix::decode(&zero).expect("decode zero-payload prefix");
    assert_eq!(decoded.payload_len, 0);
    assert_eq!(aoq_wire::validate_header_ct(&zero), 0);

    let over_len = AOQ_MAX_PAYLOAD as u32 + 1;
    let mut over_prefix = decoded;
    over_prefix.payload_len = over_len;
    let mut out = [0u8; AOQ_PREFIX_LEN];
    assert_eq!(
        over_prefix.encode(&mut out),
        Err(WireError::PayloadTooLarge),
        "encode with payload_len={over_len} must fail with PayloadTooLarge"
    );

    let mut over_buf = zero;
    over_buf[28..32].copy_from_slice(&over_len.to_be_bytes());
    assert_eq!(
        AoqPrefix::decode(&over_buf),
        Err(WireError::PayloadTooLarge),
        "decode with payload_len={over_len} must fail with PayloadTooLarge"
    );
    assert_eq!(
        aoq_wire::validate_header_ct(&over_buf),
        0xE812,
        "validate_header_ct with payload_len={over_len} must return 0xE812"
    );
}

#[test]
fn red_witness_validate_header_ct_single_field_mutations_refused() {
    let valid = canonical_prefix(64);
    assert_eq!(aoq_wire::validate_header_ct(&valid), 0);

    let mut bad_magic = valid;
    bad_magic[0] ^= 0x01;

    let mut bad_calver = valid;
    bad_calver[7] ^= 0x01;

    let mut bad_profile = valid;
    bad_profile[25] ^= 0x02;

    let mut bad_flags = valid;
    bad_flags[26] ^= 0x01;

    let mut bad_payload_len = valid;
    bad_payload_len[28..32].copy_from_slice(&(AOQ_MAX_PAYLOAD as u32 + 1).to_be_bytes());

    let mut bad_gleif_elf = valid;
    bad_gleif_elf[32] ^= 0x20;

    for (field, mutated) in [
        ("magic", bad_magic),
        ("calver", bad_calver),
        ("profile", bad_profile),
        ("flags", bad_flags),
        ("payload_len", bad_payload_len),
        ("gleif_elf", bad_gleif_elf),
    ] {
        let code = aoq_wire::validate_header_ct(&mutated);
        assert_ne!(
            code, 0,
            "validate_header_ct must return non-zero refusal code on mutated {field}"
        );
        assert_eq!(
            code, 0xE812,
            "validate_header_ct must return 0xE812 on mutated {field}"
        );
    }
}

#[test]
fn red_witness_validate_header_ct_payload_len_boundaries() {
    let min_valid = canonical_prefix(0);
    assert_eq!(
        aoq_wire::validate_header_ct(&min_valid),
        0,
        "validate_header_ct must accept payload_len=0"
    );

    let max_valid = canonical_prefix(AOQ_MAX_PAYLOAD as u32);
    assert_eq!(
        aoq_wire::validate_header_ct(&max_valid),
        0,
        "validate_header_ct must accept payload_len=AOQ_MAX_PAYLOAD"
    );

    for over_len in [AOQ_MAX_PAYLOAD as u32 + 1, u32::MAX] {
        let mut bad = max_valid;
        bad[28..32].copy_from_slice(&over_len.to_be_bytes());
        assert_eq!(
            aoq_wire::validate_header_ct(&bad),
            0xE812,
            "validate_header_ct must return 0xE812 for payload_len={over_len}"
        );
    }
}

#[test]
fn red_witness_validate_header_ct_all_zero_and_all_ff_refused() {
    let zeros = [0u8; AOQ_PREFIX_LEN];
    assert_eq!(
        aoq_wire::validate_header_ct(&zeros),
        0xE812,
        "validate_header_ct must refuse all-zero prefix"
    );
    let ones = [0xFFu8; AOQ_PREFIX_LEN];
    assert_eq!(
        aoq_wire::validate_header_ct(&ones),
        0xE812,
        "validate_header_ct must refuse all-0xFF prefix"
    );
}

#[test]
fn red_witness_validate_header_ct_alternating_55_aa_refused() {
    let pattern_55 = [0x55u8; AOQ_PREFIX_LEN];
    assert_eq!(
        aoq_wire::validate_header_ct(&pattern_55),
        0xE812,
        "validate_header_ct must refuse alternating 0x55 prefix"
    );
    let pattern_aa = [0xAAu8; AOQ_PREFIX_LEN];
    assert_eq!(
        aoq_wire::validate_header_ct(&pattern_aa),
        0xE812,
        "validate_header_ct must refuse alternating 0xAA prefix"
    );
}

#[test]
fn red_witness_decode_uniform_patterns_bad_magic() {
    for pattern in [0x00u8, 0xFFu8, 0x55u8, 0xAAu8] {
        let buf = [pattern; AOQ_PREFIX_LEN];
        assert_eq!(
            AoqPrefix::decode(&buf),
            Err(WireError::BadMagic),
            "decode must refuse uniform 0x{pattern:02X} prefix with BadMagic"
        );
    }
}

#[test]
fn red_witness_aoq1_magic_rejected() {
    let mut wire = canonical_prefix(64);
    assert_eq!(wire[3], 0x00);
    wire[3] = b'1';
    assert_eq!(&wire[0..4], b"AOQ1");
    assert_eq!(AoqPrefix::decode(&wire), Err(WireError::BadMagic));
    assert_eq!(aoq_wire::validate_header_ct(&wire), 0xE812);
}

#[test]
fn red_witness_aoq2_and_aoq01_magic_rejected() {
    for magic in [*b"AOQ2", *b"AOQ\x01"] {
        let mut wire = canonical_prefix(64);
        wire[0..4].copy_from_slice(&magic);
        assert_eq!(&wire[0..4], &magic);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadMagic),
            "magic {magic:?} must fail decode with BadMagic"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_first_byte_magic_corrupt_rejected() {
    for magic in [*b"\x00OQ\0", *b"XOQ\0"] {
        let mut wire = canonical_prefix(64);
        wire[0..4].copy_from_slice(&magic);
        assert_eq!(&wire[0..4], &magic);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadMagic),
            "magic {magic:?} must fail decode with BadMagic"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_magic_ff_and_mid_nul_rejected() {
    for magic in [*b"AOQ\xFF", *b"A\x00Q\0"] {
        let mut wire = canonical_prefix(64);
        wire[0..4].copy_from_slice(&magic);
        assert_eq!(&wire[0..4], &magic);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadMagic),
            "magic {magic:?} must fail decode with BadMagic"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_magic_lowercase_and_trailing_space_rejected() {
    for magic in [*b"aoq\0", *b"AOQ "] {
        let mut wire = canonical_prefix(64);
        wire[0..4].copy_from_slice(&magic);
        assert_eq!(&wire[0..4], &magic);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadMagic),
            "magic {magic:?} must fail decode with BadMagic"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_magic_digits_and_all_nul_rejected() {
    for magic in [*b"0123", *b"\0\0\0\0"] {
        let mut wire = canonical_prefix(64);
        wire[0..4].copy_from_slice(&magic);
        assert_eq!(&wire[0..4], &magic);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadMagic),
            "magic {magic:?} must fail decode with BadMagic"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_magic_swapped_rejected() {
    for magic in [*b"OAQ\0", *b"AQO\0"] {
        let mut wire = canonical_prefix(64);
        wire[0..4].copy_from_slice(&magic);
        assert_eq!(&wire[0..4], &magic);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadMagic),
            "magic {magic:?} must fail decode with BadMagic"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_magic_all_ff_and_high_bit_rejected() {
    for magic in [*b"\xFF\xFF\xFF\xFF", *b"\xC1\xCF\xD1\x80"] {
        let mut wire = canonical_prefix(64);
        wire[0..4].copy_from_slice(&magic);
        assert_eq!(&wire[0..4], &magic);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadMagic),
            "magic {magic:?} must fail decode with BadMagic"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_magic_truncated_and_aoq1_rejected() {
    for magic in [*b"AO\0\0", *b"AOQ1"] {
        let mut wire = canonical_prefix(64);
        wire[0..4].copy_from_slice(&magic);
        assert_eq!(&wire[0..4], &magic);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadMagic),
            "magic {magic:?} must fail decode with BadMagic"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "magic {magic:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_magic_all_32_single_bit_flips_rejected() {
    for byte in 0..4usize {
        for bit in 0..8u8 {
            let mut wire = canonical_prefix(64);
            wire[byte] ^= 1u8 << bit;
            assert_eq!(
                AoqPrefix::decode(&wire),
                Err(WireError::BadMagic),
                "magic single-bit flip at byte {byte} bit {bit} must fail decode with BadMagic"
            );
            assert_eq!(
                aoq_wire::validate_header_ct(&wire),
                0xE812,
                "magic single-bit flip at byte {byte} bit {bit} must return 0xE812 from validate_header_ct"
            );
        }
    }
}

#[test]
fn red_witness_short_and_truncated_buffers_rejected() {
    let valid = canonical_prefix(64);
    for len in [0usize, 1, 3, 4, 191] {
        let buf = &valid[..len];
        assert!(
            AoqPrefix::decode(buf).is_err(),
            "short/truncated buffer of length {len} must be rejected by AoqPrefix::decode"
        );
    }
}

#[test]
fn red_witness_calver_all_32_single_bit_flips_rejected() {
    for byte in 4..8usize {
        for bit in 0..8u8 {
            let mut wire = canonical_prefix(64);
            wire[byte] ^= 1u8 << bit;
            assert_eq!(
                AoqPrefix::decode(&wire),
                Err(WireError::BadCalver),
                "calver single-bit flip at byte {byte} bit {bit} must fail decode with BadCalver"
            );
            assert_eq!(
                aoq_wire::validate_header_ct(&wire),
                0xE812,
                "calver single-bit flip at byte {byte} bit {bit} must return 0xE812 from validate_header_ct"
            );
        }
    }
}

#[test]
fn red_witness_profile_id_all_16_single_bit_flips_classified() {
    for byte in 0x18..0x1Ausize {
        for bit in 0..8u8 {
            let mut wire = canonical_prefix(64);
            wire[byte] ^= 1u8 << bit;
            match AoqPrefix::decode(&wire) {
                Ok(decoded) => {
                    assert_ne!(
                        decoded.profile_id, PROFILE_CNSA2_NSS,
                        "profile_id single-bit flip at byte 0x{byte:02X} bit {bit} must not decode to PROFILE_CNSA2_NSS"
                    );
                    assert_eq!(
                        decoded.profile_id, PROFILE_EU_NATO_HYBRID,
                        "profile_id single-bit flip at byte 0x{byte:02X} bit {bit} decoded to unknown profile 0x{:04X}",
                        decoded.profile_id
                    );
                    assert_eq!(
                        aoq_wire::validate_header_ct(&wire),
                        0,
                        "profile_id single-bit flip at byte 0x{byte:02X} bit {bit} (PROFILE_EU_NATO_HYBRID) must return 0 from validate_header_ct"
                    );
                }
                Err(err) => {
                    assert_eq!(
                        err, WireError::BadProfile,
                        "profile_id single-bit flip at byte 0x{byte:02X} bit {bit} must fail decode with BadProfile"
                    );
                    assert_eq!(
                        aoq_wire::validate_header_ct(&wire),
                        0xE812,
                        "profile_id single-bit flip at byte 0x{byte:02X} bit {bit} must return 0xE812 from validate_header_ct"
                    );
                }
            }
        }
    }
}

#[test]
fn red_witness_flags_all_16_single_bit_flips_classified() {
    for byte in 0x1A..0x1Cusize {
        for bit in 0..8u8 {
            let mut wire = canonical_prefix(64);
            let orig_flags = u16::from_be_bytes([wire[0x1A], wire[0x1B]]);
            wire[byte] ^= 1u8 << bit;
            match AoqPrefix::decode(&wire) {
                Ok(decoded) => {
                    assert_ne!(
                        decoded.flags, orig_flags,
                        "flags single-bit flip at byte 0x{byte:02X} bit {bit} must not decode to orig_flags 0x{orig_flags:04X}"
                    );
                    assert_eq!(
                        aoq_wire::validate_header_ct(&wire),
                        0,
                        "flags single-bit flip at byte 0x{byte:02X} bit {bit} (flags=0x{:04X}) must return 0 from validate_header_ct",
                        decoded.flags
                    );
                }
                Err(err) => {
                    assert_eq!(
                        err, WireError::UnknownFlags,
                        "flags single-bit flip at byte 0x{byte:02X} bit {bit} must fail decode with UnknownFlags"
                    );
                    assert_eq!(
                        aoq_wire::validate_header_ct(&wire),
                        0xE812,
                        "flags single-bit flip at byte 0x{byte:02X} bit {bit} must return 0xE812 from validate_header_ct"
                    );
                }
            }
        }
    }
}

#[test]
fn red_witness_payload_len_over_max_edges_rejected() {
    for over_len in [
        AOQ_MAX_PAYLOAD as u32 + 1,
        AOQ_MAX_PAYLOAD as u32 + 64,
        0x00FF_FFFFu32,
        u32::MAX,
    ] {
        let mut wire = canonical_prefix(64);
        wire[0x1C..0x20].copy_from_slice(&over_len.to_be_bytes());
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::PayloadTooLarge),
            "payload_len edge {over_len} must fail decode with PayloadTooLarge"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "payload_len edge {over_len} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_gleif_elf_invalid_chars_rejected() {
    for elf in [*b"abcd", *b"AB-D", *b"AB\0D", *b"    "] {
        let mut wire = canonical_prefix(64);
        wire[0x20..0x24].copy_from_slice(&elf);
        assert_eq!(
            AoqPrefix::decode(&wire),
            Err(WireError::BadGleifElf),
            "gleif_elf {elf:?} must fail decode with BadGleifElf"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0xE812,
            "gleif_elf {elf:?} must return 0xE812 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_gleif_elf_all_alnum_valid_edges_accepted() {
    for elf in [*b"AAAA", *b"ZZZZ", *b"0000", *b"9999", *b"AB1D"] {
        let mut wire = canonical_prefix(64);
        wire[0x20..0x24].copy_from_slice(&elf);
        assert_eq!(
            AoqPrefix::decode(&wire).map(|p| p.gleif_elf),
            Ok(elf),
            "valid gleif_elf {elf:?} must decode to Ok({elf:?})"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0,
            "valid gleif_elf {elf:?} must return 0 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_all_64_single_bits_of_lease_epoch_round_trip() {
    for bit in 0..64usize {
        let mut wire = canonical_prefix(64);
        let orig_epoch = u64::from_be_bytes([
            wire[0x08], wire[0x09], wire[0x0A], wire[0x0B], wire[0x0C], wire[0x0D], wire[0x0E],
            wire[0x0F],
        ]);
        let byte = 0x08 + (bit / 8);
        let mask = 1u8 << (7 - (bit % 8));
        wire[byte] ^= mask;
        let expected_epoch = orig_epoch ^ (1u64 << (63 - bit));
        let decoded = AoqPrefix::decode(&wire).unwrap_or_else(|err| {
            panic!("lease_epoch single-bit flip at bit {bit} (byte 0x{byte:02X}, mask 0x{mask:02X}) must decode, got {err:?}")
        });
        assert_eq!(
            decoded.lease_epoch, expected_epoch,
            "lease_epoch single-bit flip at bit {bit} must round-trip to 0x{expected_epoch:016X}"
        );
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0,
            "lease_epoch single-bit flip at bit {bit} must return 0 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_all_96_single_bits_of_aead_iv_round_trip() {
    for bit in 0..96usize {
        let mut wire = canonical_prefix(64);
        let mut orig_iv = [0u8; 12];
        orig_iv.copy_from_slice(&wire[0x24..0x30]);
        let iv_idx = bit / 8;
        let mask = 1u8 << (bit % 8);
        wire[0x24 + iv_idx] ^= mask;
        let decoded = AoqPrefix::decode(&wire).unwrap_or_else(|err| {
            panic!(
                "aead_iv single-bit flip at bit {bit} (byte 0x{:02X}, mask 0x{mask:02X}) must decode, got {err:?}",
                0x24 + iv_idx
            )
        });
        assert_eq!(
            decoded.aead_iv[iv_idx],
            orig_iv[iv_idx] ^ mask,
            "aead_iv single-bit flip at bit {bit} must flip byte {iv_idx} by 0x{mask:02X}"
        );
        for i in 0..12usize {
            if i != iv_idx {
                assert_eq!(
                    decoded.aead_iv[i], orig_iv[i],
                    "aead_iv single-bit flip at bit {bit} must leave byte {i} unchanged"
                );
            }
        }
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0,
            "aead_iv single-bit flip at bit {bit} must return 0 from validate_header_ct"
        );
    }
}

#[test]
fn red_witness_all_32_single_bits_of_gleif_elf_classified() {
    for bit in 0..32usize {
        let mut wire = canonical_prefix(64);
        let mut orig_elf = [0u8; 4];
        orig_elf.copy_from_slice(&wire[0x20..0x24]);
        wire[0x20 + (bit / 8)] ^= 1u8 << (bit % 8);
        match AoqPrefix::decode(&wire) {
            Ok(decoded) => {
                assert_ne!(
                    decoded.gleif_elf, orig_elf,
                    "gleif_elf single-bit flip at bit {bit} must not decode to orig_elf {orig_elf:?}"
                );
                assert!(
                    decoded
                        .gleif_elf
                        .iter()
                        .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()),
                    "gleif_elf single-bit flip at bit {bit} decoded to invalid bytes {:?}",
                    decoded.gleif_elf
                );
                assert_eq!(
                    aoq_wire::validate_header_ct(&wire),
                    0,
                    "gleif_elf single-bit flip at bit {bit} ({:?}) must return 0 from validate_header_ct",
                    decoded.gleif_elf
                );
            }
            Err(err) => {
                assert_eq!(
                    err, WireError::BadGleifElf,
                    "gleif_elf single-bit flip at bit {bit} must fail decode with BadGleifElf"
                );
                assert_eq!(
                    aoq_wire::validate_header_ct(&wire),
                    0xE812,
                    "gleif_elf single-bit flip at bit {bit} must return 0xE812 from validate_header_ct"
                );
            }
        }
    }
}

#[test]
fn red_witness_slab_sha512_second_half_256_single_bits_round_trip() {
    for bit in 256..512usize {
        let mut wire = canonical_prefix(64);
        let mut orig_slab = [0u8; 64];
        orig_slab.copy_from_slice(&wire[0x40..0x80]);
        let slab_idx = bit / 8;
        let mask = 1u8 << (bit % 8);
        wire[0x40 + slab_idx] ^= mask;
        let decoded = AoqPrefix::decode(&wire).unwrap_or_else(|err| {
            panic!(
                "slab_sha512 single-bit flip at bit {bit} (byte 0x{:02X}, mask 0x{mask:02X}) must decode, got {err:?}",
                0x40 + slab_idx
            )
        });
        assert_eq!(
            decoded.slab_sha512[slab_idx],
            orig_slab[slab_idx] ^ mask,
            "slab_sha512 single-bit flip at bit {bit} must flip byte {slab_idx} by 0x{mask:02X}"
        );
        for i in 0..64usize {
            if i != slab_idx {
                assert_eq!(
                    decoded.slab_sha512[i], orig_slab[i],
                    "slab_sha512 single-bit flip at bit {bit} must leave byte {i} unchanged"
                );
            }
        }
        assert_eq!(
            aoq_wire::validate_header_ct(&wire),
            0,
            "slab_sha512 single-bit flip at bit {bit} must return 0 from validate_header_ct"
        );
    }
}
