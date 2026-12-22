use aoq_wire::{
    AoqPrefix, WireError, AOQ_CALVER_BCD, AOQ_MAGIC, AOQ_MAX_PAYLOAD, AOQ_PREFIX_LEN,
    FLAG_KNOWN_MASK, PROFILE_CNSA2_NSS, PROFILE_EU_NATO_HYBRID,
};

fn seq_array<const N: usize>(start: u8) -> [u8; N] {
    let mut out = [0u8; N];
    let mut i = 0;
    while i < N {
        out[i] = start.wrapping_add(i as u8);
        i += 1;
    }
    out
}

#[test]
fn encode_exact_be_offsets_0x00_to_0xc0() {
    assert_eq!(AOQ_PREFIX_LEN, 0xC0);

    let aead_iv = seq_array::<12>(0x30);
    let prefix_tag = seq_array::<16>(0x40);
    let slab_sha512 = seq_array::<64>(0x60);
    let lease_nonce = seq_array::<32>(0xA0);
    let label_binding = seq_array::<32>(0xC0);

    let prefix = AoqPrefix {
        profile_id: PROFILE_EU_NATO_HYBRID,
        flags: 0x000A,
        gleif_elf: *b"9XYZ",
        payload_len: 0x0000_ABCD,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv,
        prefix_tag,
        slab_sha512,
        lease_nonce,
        label_binding,
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x00..0x04], &AOQ_MAGIC);
    assert_eq!(&wire[0x04..0x08], &[0x26, 0x12, 0x21, 0x00]);
    assert_eq!(
        &wire[0x08..0x10],
        &[0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]
    );
    assert_eq!(
        &wire[0x10..0x18],
        &[0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18]
    );
    assert_eq!(&wire[0x18..0x1A], &[0x00, 0x15]);
    assert_eq!(&wire[0x1A..0x1C], &[0x00, 0x0A]);
    assert_eq!(&wire[0x1C..0x20], &[0x00, 0x00, 0xAB, 0xCD]);
    assert_eq!(&wire[0x20..0x24], b"9XYZ");
    assert_eq!(&wire[0x24..0x30], &aead_iv);
    assert_eq!(&wire[0x30..0x40], &prefix_tag);
    assert_eq!(&wire[0x40..0x80], &slab_sha512);
    assert_eq!(&wire[0x80..0xA0], &lease_nonce);
    assert_eq!(&wire[0xA0..0xC0], &label_binding);

    let mut expected = [0u8; 0xC0];
    expected[0x00..0x04].copy_from_slice(b"AOQ\0");
    expected[0x04..0x08].copy_from_slice(&AOQ_CALVER_BCD.to_be_bytes());
    expected[0x08..0x10].copy_from_slice(&0x0102_0304_0506_0708u64.to_be_bytes());
    expected[0x10..0x18].copy_from_slice(&0x1112_1314_1516_1718u64.to_be_bytes());
    expected[0x18..0x1A].copy_from_slice(&0x0015u16.to_be_bytes());
    expected[0x1A..0x1C].copy_from_slice(&0x000Au16.to_be_bytes());
    expected[0x1C..0x20].copy_from_slice(&0x0000_ABCDu32.to_be_bytes());
    expected[0x20..0x24].copy_from_slice(b"9XYZ");
    expected[0x24..0x30].copy_from_slice(&aead_iv);
    expected[0x30..0x40].copy_from_slice(&prefix_tag);
    expected[0x40..0x80].copy_from_slice(&slab_sha512);
    expected[0x80..0xA0].copy_from_slice(&lease_nonce);
    expected[0xA0..0xC0].copy_from_slice(&label_binding);
    assert_eq!(wire, expected);

    assert_eq!(AoqPrefix::decode(&wire), Ok(prefix));
}

#[test]
fn decode_exact_be_offsets_and_field_isolation() {
    let mut raw = [0u8; 0xC0];
    raw[0x00..0x04].copy_from_slice(b"AOQ\0");
    raw[0x04..0x08].copy_from_slice(&[0x26, 0x12, 0x21, 0x00]);
    raw[0x08..0x10].copy_from_slice(&[0x80, 0x70, 0x60, 0x50, 0x40, 0x30, 0x20, 0x10]);
    raw[0x10..0x18].copy_from_slice(&[0xFE, 0xDC, 0xBA, 0x98, 0x76, 0x54, 0x32, 0x10]);
    raw[0x18..0x1A].copy_from_slice(&[0x00, 0x14]);
    raw[0x1A..0x1C].copy_from_slice(&[0x00, 0x0D]);
    raw[0x1C..0x20].copy_from_slice(&[0x00, 0x00, 0x12, 0x34]);
    raw[0x20..0x24].copy_from_slice(b"US01");
    let aead_iv = seq_array::<12>(0x01);
    let prefix_tag = seq_array::<16>(0x21);
    let slab_sha512 = seq_array::<64>(0x41);
    let lease_nonce = seq_array::<32>(0x81);
    let label_binding = seq_array::<32>(0xD0);
    raw[0x24..0x30].copy_from_slice(&aead_iv);
    raw[0x30..0x40].copy_from_slice(&prefix_tag);
    raw[0x40..0x80].copy_from_slice(&slab_sha512);
    raw[0x80..0xA0].copy_from_slice(&lease_nonce);
    raw[0xA0..0xC0].copy_from_slice(&label_binding);

    let base = AoqPrefix::decode(&raw).expect("raw 0xC0 BE frame must decode");
    assert_eq!(base.lease_epoch, 0x8070_6050_4030_2010);
    assert_eq!(base.frame_seq, 0xFEDC_BA98_7654_3210);
    assert_eq!(base.profile_id, PROFILE_CNSA2_NSS);
    assert_eq!(base.flags, 0x000D);
    assert_eq!(base.payload_len, 0x0000_1234);
    assert_eq!(base.gleif_elf, *b"US01");
    assert_eq!(base.aead_iv, aead_iv);
    assert_eq!(base.prefix_tag, prefix_tag);
    assert_eq!(base.slab_sha512, slab_sha512);
    assert_eq!(base.lease_nonce, lease_nonce);
    assert_eq!(base.label_binding, label_binding);

    // Every byte in 0x08..0x10 maps strictly to lease_epoch in BE order.
    for offset in 0x08..0x10 {
        let mut mutated = raw;
        mutated[offset] ^= 0x01;
        let dec = AoqPrefix::decode(&mutated).unwrap();
        let shift = (0x0F - offset) * 8;
        assert_eq!(dec.lease_epoch, base.lease_epoch ^ (1u64 << shift));
        assert_eq!(dec.frame_seq, base.frame_seq);
    }

    // Every byte in 0x10..0x18 maps strictly to frame_seq in BE order.
    for offset in 0x10..0x18 {
        let mut mutated = raw;
        mutated[offset] ^= 0x01;
        let dec = AoqPrefix::decode(&mutated).unwrap();
        let shift = (0x17 - offset) * 8;
        assert_eq!(dec.frame_seq, base.frame_seq ^ (1u64 << shift));
        assert_eq!(dec.lease_epoch, base.lease_epoch);
    }

    // 0x18..0x1A maps to profile_id (0x0014 <-> 0x0015).
    {
        let mut mutated = raw;
        mutated[0x19] ^= 0x01;
        let dec = AoqPrefix::decode(&mutated).unwrap();
        assert_eq!(dec.profile_id, PROFILE_EU_NATO_HYBRID);
        assert_eq!(dec.flags, base.flags);
    }

    // 0x1A..0x1C maps to flags (low nibble within FLAG_KNOWN_MASK).
    {
        let mut mutated = raw;
        mutated[0x1B] ^= 0x02 & (FLAG_KNOWN_MASK as u8);
        let dec = AoqPrefix::decode(&mutated).unwrap();
        assert_eq!(dec.flags, base.flags ^ 0x0002);
        assert_eq!(dec.profile_id, base.profile_id);
        assert_eq!(dec.payload_len, base.payload_len);
    }

    // 0x1C..0x20 maps to payload_len in BE order, including max 65_536 at 0x1D.
    for offset in 0x1E..0x20 {
        let mut mutated = raw;
        mutated[offset] ^= 0x01;
        let dec = AoqPrefix::decode(&mutated).unwrap();
        let shift = (0x1F - offset) * 8;
        assert_eq!(dec.payload_len, base.payload_len ^ (1u32 << shift));
        assert_eq!(dec.flags, base.flags);
        assert_eq!(dec.gleif_elf, base.gleif_elf);
    }
    {
        let mut max_len = raw;
        max_len[0x1C..0x20].copy_from_slice(&(AOQ_MAX_PAYLOAD as u32).to_be_bytes());
        assert_eq!(&max_len[0x1C..0x20], &[0x00, 0x01, 0x00, 0x00]);
        let dec = AoqPrefix::decode(&max_len).unwrap();
        assert_eq!(dec.payload_len, 65_536);
    }

    // 0x20..0x24 maps strictly to gleif_elf.
    for offset in 0x20..0x24 {
        let mut mutated = raw;
        mutated[offset] = b'Z';
        let dec = AoqPrefix::decode(&mutated).unwrap();
        let mut expected_elf = base.gleif_elf;
        expected_elf[offset - 0x20] = b'Z';
        assert_eq!(dec.gleif_elf, expected_elf);
        assert_eq!(dec.payload_len, base.payload_len);
        assert_eq!(dec.aead_iv, base.aead_iv);
    }

    // 0xA0..0xC0 maps strictly to label_binding.
    for offset in 0xA0..0xC0 {
        let mut mutated = raw;
        mutated[offset] ^= 0x5A;
        let dec = AoqPrefix::decode(&mut mutated).unwrap();
        let mut expected_lb = base.label_binding;
        expected_lb[offset - 0xA0] ^= 0x5A;
        assert_eq!(dec.label_binding, expected_lb);
        assert_eq!(dec.lease_nonce, base.lease_nonce);
    }
}

#[test]
fn be_endianness_and_offset_red_witnesses() {
    let mut raw = [0u8; 0xC0];
    raw[0x00..0x04].copy_from_slice(&AOQ_MAGIC);
    raw[0x04..0x08].copy_from_slice(&AOQ_CALVER_BCD.to_be_bytes());
    raw[0x08..0x10].copy_from_slice(&0x0102_0304_0506_0708u64.to_be_bytes());
    raw[0x10..0x18].copy_from_slice(&0x1112_1314_1516_1718u64.to_be_bytes());
    raw[0x18..0x1A].copy_from_slice(&PROFILE_CNSA2_NSS.to_be_bytes());
    raw[0x1A..0x1C].copy_from_slice(&0x0001u16.to_be_bytes());
    raw[0x1C..0x20].copy_from_slice(&64u32.to_be_bytes());
    raw[0x20..0x24].copy_from_slice(b"ABCD");

    // Truncation at 0xBF must fail closed.
    assert_eq!(AoqPrefix::decode(&raw[..0xBF]), Err(WireError::Truncated));

    // Little-endian calver at 0x04..0x08 must fail closed.
    let mut le_calver = raw;
    le_calver[0x04..0x08].copy_from_slice(&AOQ_CALVER_BCD.to_le_bytes());
    assert_eq!(AoqPrefix::decode(&le_calver), Err(WireError::BadCalver));

    // Little-endian profile_id (0x1400) at 0x18..0x1A must fail closed.
    let mut le_profile = raw;
    le_profile[0x18..0x1A].copy_from_slice(&PROFILE_CNSA2_NSS.to_le_bytes());
    assert_eq!(AoqPrefix::decode(&le_profile), Err(WireError::BadProfile));

    // Little-endian flags (0x0100) at 0x1A..0x1C must fail closed.
    let mut le_flags = raw;
    le_flags[0x1A..0x1C].copy_from_slice(&0x0001u16.to_le_bytes());
    assert_eq!(AoqPrefix::decode(&le_flags), Err(WireError::UnknownFlags));

    // Little-endian payload_len (64 -> 0x4000_0000) at 0x1C..0x20 must fail closed.
    let mut le_len = raw;
    le_len[0x1C..0x20].copy_from_slice(&64u32.to_le_bytes());
    assert_eq!(AoqPrefix::decode(&le_len), Err(WireError::PayloadTooLarge));

    // Little-endian lease_epoch and frame_seq must NOT decode as the BE values.
    let mut le_counters = raw;
    le_counters[0x08..0x10].copy_from_slice(&0x0102_0304_0506_0708u64.to_le_bytes());
    le_counters[0x10..0x18].copy_from_slice(&0x1112_1314_1516_1718u64.to_le_bytes());
    let dec = AoqPrefix::decode(&le_counters).unwrap();
    assert_eq!(dec.lease_epoch, 0x0807_0605_0403_0201);
    assert_eq!(dec.frame_seq, 0x1817_1615_1413_1211);

    // Every byte of magic (0x00..0x04) and gleif_elf (0x20..0x24) is checked.
    for offset in 0x00..0x04 {
        let mut bad_magic = raw;
        bad_magic[offset] ^= 0xFF;
        assert_eq!(AoqPrefix::decode(&bad_magic), Err(WireError::BadMagic));
    }
    for offset in 0x20..0x24 {
        let mut bad_elf = raw;
        bad_elf[offset] = b'a';
        assert_eq!(AoqPrefix::decode(&bad_elf), Err(WireError::BadGleifElf));
    }
}

#[test]
fn validate_header_ct_accepts_valid_and_refuses_bad_fields() {
    let mut raw = [0u8; AOQ_PREFIX_LEN];
    raw[0x00..0x04].copy_from_slice(&AOQ_MAGIC);
    raw[0x04..0x08].copy_from_slice(&AOQ_CALVER_BCD.to_be_bytes());
    raw[0x08..0x10].copy_from_slice(&0x0102_0304_0506_0708u64.to_be_bytes());
    raw[0x10..0x18].copy_from_slice(&0x1112_1314_1516_1718u64.to_be_bytes());
    raw[0x18..0x1A].copy_from_slice(&PROFILE_CNSA2_NSS.to_be_bytes());
    raw[0x1A..0x1C].copy_from_slice(&FLAG_KNOWN_MASK.to_be_bytes());
    raw[0x1C..0x20].copy_from_slice(&(AOQ_MAX_PAYLOAD as u32).to_be_bytes());
    raw[0x20..0x24].copy_from_slice(b"US01");

    // Valid 0x0014 (cnsa2-nss) and 0x0015 (eu-nato-hybrid) prefixes return 0.
    assert_eq!(aoq_wire::validate_header_ct(&raw), 0);

    let mut hybrid = raw;
    hybrid[0x18..0x1A].copy_from_slice(&PROFILE_EU_NATO_HYBRID.to_be_bytes());
    assert_eq!(aoq_wire::validate_header_ct(&hybrid), 0);

    // Bad magic.
    let mut bad_magic = raw;
    bad_magic[0x00] = b'X';
    assert_eq!(aoq_wire::validate_header_ct(&bad_magic), 0xE812);

    // Bad calver.
    let mut bad_calver = raw;
    bad_calver[0x04..0x08].copy_from_slice(&0x2612_2000u32.to_be_bytes());
    assert_eq!(aoq_wire::validate_header_ct(&bad_calver), 0xE812);

    // Unsupported profile 0x0016.
    let mut bad_profile = raw;
    bad_profile[0x18..0x1A].copy_from_slice(&0x0016u16.to_be_bytes());
    assert_eq!(aoq_wire::validate_header_ct(&bad_profile), 0xE812);

    // Unknown flag 0x0010.
    let mut bad_flag = raw;
    bad_flag[0x1A..0x1C].copy_from_slice(&0x0010u16.to_be_bytes());
    assert_eq!(aoq_wire::validate_header_ct(&bad_flag), 0xE812);

    // Oversize payload_len = 65_537.
    let mut bad_len = raw;
    bad_len[0x1C..0x20].copy_from_slice(&65_537u32.to_be_bytes());
    assert_eq!(aoq_wire::validate_header_ct(&bad_len), 0xE812);

    // Lowercase gleif_elf.
    let mut bad_elf = raw;
    bad_elf[0x20..0x24].copy_from_slice(b"us01");
    assert_eq!(aoq_wire::validate_header_ct(&bad_elf), 0xE812);
}

#[test]
fn ct_profile_ok_accepts_only_0x0014_and_0x0015() {
    assert_eq!(aoq_wire::ct_profile_ok(0x0014), u64::MAX);
    assert_eq!(aoq_wire::ct_profile_ok(0x0015), u64::MAX);

    for rejected in [0x0000u16, 0x0013, 0x0016, 0xFFFF] {
        assert_eq!(aoq_wire::ct_profile_ok(rejected), 0);
    }
}

#[test]
fn ct_flags_ok_allows_known_mask_and_refuses_reserved() {
    assert_eq!(aoq_wire::ct_flags_ok(0x0000), u64::MAX);
    assert_eq!(aoq_wire::ct_flags_ok(0x000F), u64::MAX);

    for reserved in [0x0010u16, 0x8000, 0xFFFF] {
        assert_eq!(aoq_wire::ct_flags_ok(reserved), 0);
    }
}

#[test]
fn ct_payload_len_ok_boundaries() {
    for accepted in [0u32, 1, 64, 65_536] {
        assert_eq!(aoq_wire::ct_payload_len_ok(accepted), u64::MAX);
    }

    for rejected in [65_537u32, 131_072, u32::MAX] {
        assert_eq!(aoq_wire::ct_payload_len_ok(rejected), 0);
    }
}

#[test]
fn ct_calver_ok_accepts_only_26122100() {
    assert_eq!(aoq_wire::ct_calver_ok(0x2612_2100), u64::MAX);

    for rejected in [0x0000_0000u32, 0x2612_2000, 0x2612_2101, 0xFFFF_FFFF] {
        assert_eq!(aoq_wire::ct_calver_ok(rejected), 0);
    }
}

#[test]
fn ct_magic_ok_accepts_only_aoq_nul() {
    assert_eq!(aoq_wire::ct_magic_ok(*b"AOQ\0"), u64::MAX);

    for rejected in [*b"AOQ1", *b"aoq\0", *b"\0\0\0\0", *b"XXXX"] {
        assert_eq!(aoq_wire::ct_magic_ok(rejected), 0);
    }
}

#[test]
fn ct_gleif_elf_ok_ascii_alnum_upper_only() {
    for accepted in [*b"ABCD", *b"0Z9A", *b"9999"] {
        assert_eq!(aoq_wire::ct_gleif_elf_ok(accepted), u64::MAX);
    }

    for rejected in [*b"abcd", *b"ABcD", *b"AB-D", *b"    ", *b"\0\0\0\0"] {
        assert_eq!(aoq_wire::ct_gleif_elf_ok(rejected), 0);
    }
}

#[test]
fn ct_gleif_elf_ok_digit_and_upper_edges() {
    for accepted in [b'0', b'9', b'A', b'Z'] {
        assert_eq!(aoq_wire::ct_gleif_elf_ok([accepted; 4]), u64::MAX);
    }

    for rejected in [b'/', b':', b'@', b'['] {
        assert_eq!(aoq_wire::ct_gleif_elf_ok([rejected; 4]), 0);
    }
}

#[test]
fn encode_decode_preserves_full_64b_slab_sha512() {
    let slab_sha512 = seq_array::<64>(0x00);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512,
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x40..0x80], &slab_sha512);
    for i in 0..64 {
        assert_eq!(wire[0x40 + i], i as u8);
    }

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.slab_sha512, slab_sha512);
    assert_eq!(decoded, prefix);
}

#[test]
fn encode_decode_preserves_32b_nonce_and_label_binding() {
    let lease_nonce = seq_array::<32>(0x10);
    let label_binding = seq_array::<32>(0x80);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce,
        label_binding,
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x80..0xA0], &lease_nonce);
    assert_eq!(&wire[0xA0..0xC0], &label_binding);
    for i in 0..32 {
        assert_eq!(wire[0x80 + i], 0x10u8.wrapping_add(i as u8));
        assert_eq!(wire[0xA0 + i], 0x80u8.wrapping_add(i as u8));
        assert_ne!(wire[0x80 + i], wire[0xA0 + i]);
    }

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.lease_nonce, lease_nonce);
    assert_eq!(decoded.label_binding, label_binding);
    assert_eq!(decoded, prefix);

    for i in 0..32 {
        let mut mutated = wire;
        mutated[0x80 + i] ^= 0x55;
        let dec = AoqPrefix::decode(&mutated).expect("mutated lease_nonce must decode");
        let mut expected_nonce = lease_nonce;
        expected_nonce[i] ^= 0x55;
        assert_eq!(dec.lease_nonce, expected_nonce);
        assert_eq!(dec.label_binding, label_binding);
        assert_eq!(dec.slab_sha512, prefix.slab_sha512);
    }

    for i in 0..32 {
        let mut mutated = wire;
        mutated[0xA0 + i] ^= 0xA5;
        let dec = AoqPrefix::decode(&mutated).expect("mutated label_binding must decode");
        let mut expected_label = label_binding;
        expected_label[i] ^= 0xA5;
        assert_eq!(dec.label_binding, expected_label);
        assert_eq!(dec.lease_nonce, lease_nonce);
        assert_eq!(dec.slab_sha512, prefix.slab_sha512);
    }
}

#[test]
fn encode_decode_preserves_epoch_and_seq_u64_max() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: u64::MAX,
        frame_seq: u64::MAX - 1,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xCC; 64],
        lease_nonce: [0xDD; 32],
        label_binding: [0xEE; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x08..0x10], &[0xFF; 8]);
    assert_eq!(
        &wire[0x10..0x18],
        &[0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFE]
    );
    assert_eq!(&wire[0x08..0x10], &u64::MAX.to_be_bytes());
    assert_eq!(&wire[0x10..0x18], &(u64::MAX - 1).to_be_bytes());

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.lease_epoch, u64::MAX);
    assert_eq!(decoded.frame_seq, u64::MAX - 1);
    assert_eq!(decoded, prefix);
}

#[test]
fn encode_decode_preserves_iv_and_prefix_tag() {
    let aead_iv = seq_array::<12>(0x10);
    let prefix_tag = seq_array::<16>(0x80);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv,
        prefix_tag,
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x24..0x30], &aead_iv);
    assert_eq!(&wire[0x30..0x40], &prefix_tag);
    for i in 0..12 {
        assert_eq!(wire[0x24 + i], 0x10u8.wrapping_add(i as u8));
        assert_ne!(wire[0x24 + i], wire[0x30 + i]);
    }
    for i in 0..16 {
        assert_eq!(wire[0x30 + i], 0x80u8.wrapping_add(i as u8));
    }

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.aead_iv, aead_iv);
    assert_eq!(decoded.prefix_tag, prefix_tag);
    assert_eq!(decoded, prefix);

    for i in 0..12 {
        let mut mutated = wire;
        mutated[0x24 + i] ^= 0x55;
        let dec = AoqPrefix::decode(&mutated).expect("mutated aead_iv must decode");
        let mut expected_iv = aead_iv;
        expected_iv[i] ^= 0x55;
        assert_eq!(dec.aead_iv, expected_iv);
        assert_eq!(dec.prefix_tag, prefix_tag);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
        assert_eq!(dec.slab_sha512, prefix.slab_sha512);
    }

    for i in 0..16 {
        let mut mutated = wire;
        mutated[0x30 + i] ^= 0xA5;
        let dec = AoqPrefix::decode(&mutated).expect("mutated prefix_tag must decode");
        let mut expected_tag = prefix_tag;
        expected_tag[i] ^= 0xA5;
        assert_eq!(dec.prefix_tag, expected_tag);
        assert_eq!(dec.aead_iv, aead_iv);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
        assert_eq!(dec.slab_sha512, prefix.slab_sha512);
    }
}

#[test]
fn encode_decode_preserves_slab_sha512_and_lease_nonce() {
    let slab_sha512 = seq_array::<64>(0x20);
    let lease_nonce = seq_array::<32>(0xA0);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512,
        lease_nonce,
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x40..0x80], &slab_sha512);
    assert_eq!(&wire[0x80..0xA0], &lease_nonce);
    for i in 0..64 {
        assert_eq!(wire[0x40 + i], 0x20u8.wrapping_add(i as u8));
    }
    for i in 0..32 {
        assert_eq!(wire[0x80 + i], 0xA0u8.wrapping_add(i as u8));
        assert_ne!(wire[0x40 + i], wire[0x80 + i]);
    }

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.slab_sha512, slab_sha512);
    assert_eq!(decoded.lease_nonce, lease_nonce);
    assert_eq!(decoded, prefix);

    for i in 0..64 {
        let mut mutated = wire;
        mutated[0x40 + i] ^= 0x55;
        let dec = AoqPrefix::decode(&mutated).expect("mutated slab_sha512 must decode");
        let mut expected_slab = slab_sha512;
        expected_slab[i] ^= 0x55;
        assert_eq!(dec.slab_sha512, expected_slab);
        assert_eq!(dec.prefix_tag, prefix.prefix_tag);
        assert_eq!(dec.lease_nonce, lease_nonce);
        assert_eq!(dec.label_binding, prefix.label_binding);
    }

    for i in 0..32 {
        let mut mutated = wire;
        mutated[0x80 + i] ^= 0xA5;
        let dec = AoqPrefix::decode(&mutated).expect("mutated lease_nonce must decode");
        let mut expected_nonce = lease_nonce;
        expected_nonce[i] ^= 0xA5;
        assert_eq!(dec.lease_nonce, expected_nonce);
        assert_eq!(dec.slab_sha512, slab_sha512);
        assert_eq!(dec.prefix_tag, prefix.prefix_tag);
        assert_eq!(dec.label_binding, prefix.label_binding);
    }
}

#[test]
fn encode_decode_preserves_prefix_tag_and_slab_sha512() {
    let prefix_tag = seq_array::<16>(0x10);
    let slab_sha512 = seq_array::<64>(0x80);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag,
        slab_sha512,
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x30..0x40], &prefix_tag);
    assert_eq!(&wire[0x40..0x80], &slab_sha512);
    for i in 0..16 {
        assert_eq!(wire[0x30 + i], 0x10u8.wrapping_add(i as u8));
        assert_ne!(wire[0x30 + i], wire[0x40 + i]);
    }
    for i in 0..64 {
        assert_eq!(wire[0x40 + i], 0x80u8.wrapping_add(i as u8));
    }

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.prefix_tag, prefix_tag);
    assert_eq!(decoded.slab_sha512, slab_sha512);
    assert_eq!(decoded, prefix);

    for i in 0..16 {
        let mut mutated = wire;
        mutated[0x30 + i] ^= 0x55;
        let dec = AoqPrefix::decode(&mutated).expect("mutated prefix_tag must decode");
        let mut expected_tag = prefix_tag;
        expected_tag[i] ^= 0x55;
        assert_eq!(dec.prefix_tag, expected_tag);
        assert_eq!(dec.aead_iv, prefix.aead_iv);
        assert_eq!(dec.slab_sha512, slab_sha512);
        assert_eq!(dec.lease_nonce, prefix.lease_nonce);
    }

    for i in 0..64 {
        let mut mutated = wire;
        mutated[0x40 + i] ^= 0xA5;
        let dec = AoqPrefix::decode(&mutated).expect("mutated slab_sha512 must decode");
        let mut expected_slab = slab_sha512;
        expected_slab[i] ^= 0xA5;
        assert_eq!(dec.slab_sha512, expected_slab);
        assert_eq!(dec.prefix_tag, prefix_tag);
        assert_eq!(dec.aead_iv, prefix.aead_iv);
        assert_eq!(dec.lease_nonce, prefix.lease_nonce);
    }
}

#[test]
fn encode_decode_preserves_flags_and_payload_len() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0005,
        gleif_elf: *b"US01",
        payload_len: 0x0000_1234,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x1A..0x1C], &[0x00, 0x05]);
    assert_eq!(&wire[0x1C..0x20], &[0x00, 0x00, 0x12, 0x34]);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.flags, 0x0005);
    assert_eq!(decoded.payload_len, 0x0000_1234);
    assert_eq!(decoded, prefix);

    // 0x1A: high byte of flags is outside FLAG_KNOWN_MASK.
    {
        let mut mutated = wire;
        mutated[0x1A] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::UnknownFlags));
    }

    // 0x1B: low nibble mutates flags in isolation; upper nibble fails closed.
    {
        let mut mutated = wire;
        mutated[0x1B] ^= 0x02;
        let dec = AoqPrefix::decode(&mutated).expect("known flag mutation must decode");
        assert_eq!(dec.flags, prefix.flags ^ 0x0002);
        assert_eq!(dec.payload_len, prefix.payload_len);
        assert_eq!(dec.profile_id, prefix.profile_id);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
    }
    {
        let mut mutated = wire;
        mutated[0x1B] ^= 0x10;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::UnknownFlags));
    }

    // 0x1C..0x1E: high bytes of payload_len push past AOQ_MAX_PAYLOAD (65_536).
    for offset in 0x1C..0x1E {
        let mut mutated = wire;
        mutated[offset] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::PayloadTooLarge));
    }

    // 0x1E..0x20: low 16 bits of payload_len mutate in BE order without disturbing neighbors.
    for (offset, mask, shift) in [(0x1E, 0x55u8, 8u32), (0x1F, 0xA5u8, 0u32)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("in-range payload_len mutation must decode");
        assert_eq!(dec.payload_len, prefix.payload_len ^ ((mask as u32) << shift));
        assert_eq!(dec.flags, prefix.flags);
        assert_eq!(dec.profile_id, prefix.profile_id);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
    }
}

#[test]
fn encode_decode_preserves_profile_id_and_flags() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0005,
        gleif_elf: *b"US01",
        payload_len: 0x0000_1234,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x18..0x1A], &[0x00, 0x14]);
    assert_eq!(&wire[0x1A..0x1C], &[0x00, 0x05]);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.profile_id, PROFILE_CNSA2_NSS);
    assert_eq!(decoded.flags, 0x0005);
    assert_eq!(decoded, prefix);

    // 0x18: high byte of profile_id must fail closed.
    {
        let mut mutated = wire;
        mutated[0x18] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadProfile));
    }

    // 0x19: 0x0014 <-> 0x0015 toggles profile_id in isolation; unknown profiles fail closed.
    {
        let mut mutated = wire;
        mutated[0x19] ^= 0x01;
        let dec = AoqPrefix::decode(&mutated).expect("valid profile mutation must decode");
        assert_eq!(dec.profile_id, PROFILE_EU_NATO_HYBRID);
        assert_eq!(dec.flags, prefix.flags);
        assert_eq!(dec.frame_seq, prefix.frame_seq);
        assert_eq!(dec.payload_len, prefix.payload_len);
    }
    {
        let mut mutated = wire;
        mutated[0x19] ^= 0x02;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadProfile));
    }

    // 0x1A: high byte of flags is outside FLAG_KNOWN_MASK.
    {
        let mut mutated = wire;
        mutated[0x1A] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::UnknownFlags));
    }

    // 0x1B: low nibble mutates flags in isolation; upper nibble fails closed.
    {
        let mut mutated = wire;
        mutated[0x1B] ^= 0x0A;
        let dec = AoqPrefix::decode(&mutated).expect("known flag mutation must decode");
        assert_eq!(dec.flags, prefix.flags ^ 0x000A);
        assert_eq!(dec.profile_id, prefix.profile_id);
        assert_eq!(dec.frame_seq, prefix.frame_seq);
        assert_eq!(dec.payload_len, prefix.payload_len);
    }
    {
        let mut mutated = wire;
        mutated[0x1B] ^= 0x10;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::UnknownFlags));
    }
}

#[test]
fn encode_decode_preserves_gleif_elf_and_aead_iv() {
    let aead_iv = seq_array::<12>(0x10);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0005,
        gleif_elf: *b"ABCD",
        payload_len: 0x0000_1234,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv,
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x20..0x24], b"ABCD");
    assert_eq!(&wire[0x24..0x30], &aead_iv);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.gleif_elf, *b"ABCD");
    assert_eq!(decoded.aead_iv, aead_iv);
    assert_eq!(decoded, prefix);

    // 0x20..0x24: valid uppercase XOR (0x10 -> QRST) isolates gleif_elf; lowercase XOR (0x20) fails closed.
    for i in 0..4 {
        let mut mutated = wire;
        mutated[0x20 + i] ^= 0x10;
        let dec = AoqPrefix::decode(&mutated).expect("valid gleif_elf mutation must decode");
        let mut expected_elf = prefix.gleif_elf;
        expected_elf[i] ^= 0x10;
        assert_eq!(dec.gleif_elf, expected_elf);
        assert_eq!(dec.payload_len, prefix.payload_len);
        assert_eq!(dec.aead_iv, aead_iv);
        assert_eq!(dec.prefix_tag, prefix.prefix_tag);

        let mut bad = wire;
        bad[0x20 + i] ^= 0x20;
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadGleifElf));
    }

    // 0x24..0x30: every byte of aead_iv mutates in isolation without disturbing neighbors.
    for i in 0..12 {
        let mut mutated = wire;
        mutated[0x24 + i] ^= 0x55;
        let dec = AoqPrefix::decode(&mutated).expect("mutated aead_iv must decode");
        let mut expected_iv = aead_iv;
        expected_iv[i] ^= 0x55;
        assert_eq!(dec.aead_iv, expected_iv);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
        assert_eq!(dec.payload_len, prefix.payload_len);
        assert_eq!(dec.prefix_tag, prefix.prefix_tag);
    }
}

#[test]
fn encode_decode_preserves_payload_len_and_gleif_elf() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0005,
        gleif_elf: *b"ABCD",
        payload_len: 0x0000_1234,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x1C..0x20], &[0x00, 0x00, 0x12, 0x34]);
    assert_eq!(&wire[0x20..0x24], b"ABCD");

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.payload_len, 0x0000_1234);
    assert_eq!(decoded.gleif_elf, *b"ABCD");
    assert_eq!(decoded, prefix);

    // 0x1C..0x1E: high bytes of payload_len push past AOQ_MAX_PAYLOAD (65_536).
    for offset in 0x1C..0x1E {
        let mut mutated = wire;
        mutated[offset] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::PayloadTooLarge));
    }

    // 0x1E..0x20: low 16 bits of payload_len mutate in BE order without disturbing neighbors.
    for (offset, mask, shift) in [(0x1E, 0x55u8, 8u32), (0x1F, 0xA5u8, 0u32)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("in-range payload_len mutation must decode");
        assert_eq!(dec.payload_len, prefix.payload_len ^ ((mask as u32) << shift));
        assert_eq!(dec.flags, prefix.flags);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
        assert_eq!(dec.aead_iv, prefix.aead_iv);
    }

    // 0x20..0x24: valid uppercase XOR (0x10 -> QRST) isolates gleif_elf; lowercase XOR (0x20) fails closed.
    for i in 0..4 {
        let mut mutated = wire;
        mutated[0x20 + i] ^= 0x10;
        let dec = AoqPrefix::decode(&mutated).expect("valid gleif_elf mutation must decode");
        let mut expected_elf = prefix.gleif_elf;
        expected_elf[i] ^= 0x10;
        assert_eq!(dec.gleif_elf, expected_elf);
        assert_eq!(dec.flags, prefix.flags);
        assert_eq!(dec.payload_len, prefix.payload_len);
        assert_eq!(dec.aead_iv, prefix.aead_iv);

        let mut bad = wire;
        bad[0x20 + i] ^= 0x20;
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadGleifElf));
    }
}

#[test]
fn encode_decode_preserves_magic_and_calver() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0005,
        gleif_elf: *b"ABCD",
        payload_len: 0x0000_1234,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x00..0x04], &AOQ_MAGIC);
    assert_eq!(&wire[0x00..0x04], b"AOQ\0");
    assert_eq!(&wire[0x04..0x08], &AOQ_CALVER_BCD.to_be_bytes());
    assert_eq!(&wire[0x04..0x08], &[0x26, 0x12, 0x21, 0x00]);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded, prefix);

    // 0x00..0x04: every byte of magic is checked; single-byte XOR fails closed.
    for offset in 0x00..0x04 {
        let mut mutated = wire;
        mutated[offset] ^= 0x55;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadMagic));
    }

    // 0x04..0x08: every byte of calver (BE) is checked; single-byte XOR fails closed.
    for offset in 0x04..0x08 {
        let mut mutated = wire;
        mutated[offset] ^= 0xA5;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadCalver));
    }
}

#[test]
fn encode_decode_preserves_calver_and_lease_epoch() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0005,
        gleif_elf: *b"ABCD",
        payload_len: 0x0000_1234,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x04..0x08], &AOQ_CALVER_BCD.to_be_bytes());
    assert_eq!(&wire[0x04..0x08], &[0x26, 0x12, 0x21, 0x00]);
    assert_eq!(&wire[0x08..0x10], &prefix.lease_epoch.to_be_bytes());
    assert_eq!(
        &wire[0x08..0x10],
        &[0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]
    );

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.lease_epoch, prefix.lease_epoch);
    assert_eq!(decoded, prefix);

    // 0x04..0x08: every byte of calver (BE) is checked; single-byte XOR fails closed.
    for offset in 0x04..0x08 {
        let mut mutated = wire;
        mutated[offset] ^= 0x55;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadCalver));
    }

    // 0x08..0x10: every byte of lease_epoch mutates strictly in BE order without disturbing neighbors.
    for offset in 0x08..0x10 {
        let mut mutated = wire;
        mutated[offset] ^= 0xA5;
        let dec = AoqPrefix::decode(&mutated).expect("mutated lease_epoch must decode");
        let shift = (0x0F - offset) * 8;
        assert_eq!(dec.lease_epoch, prefix.lease_epoch ^ (0xA5u64 << shift));
        assert_eq!(dec.frame_seq, prefix.frame_seq);
        assert_eq!(dec.profile_id, prefix.profile_id);
        assert_eq!(dec.flags, prefix.flags);
        assert_eq!(dec.payload_len, prefix.payload_len);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
    }
}

#[test]
fn encode_decode_preserves_frame_seq_and_profile_id() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0005,
        gleif_elf: *b"ABCD",
        payload_len: 0x0000_1234,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x10..0x18], &prefix.frame_seq.to_be_bytes());
    assert_eq!(
        &wire[0x10..0x18],
        &[0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18]
    );
    assert_eq!(&wire[0x18..0x1A], &prefix.profile_id.to_be_bytes());
    assert_eq!(&wire[0x18..0x1A], &[0x00, 0x14]);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.frame_seq, prefix.frame_seq);
    assert_eq!(decoded.profile_id, PROFILE_CNSA2_NSS);
    assert_eq!(decoded, prefix);

    // 0x10..0x18: every byte of frame_seq mutates strictly in BE order without disturbing neighbors.
    for offset in 0x10..0x18 {
        let mut mutated = wire;
        mutated[offset] ^= 0xA5;
        let dec = AoqPrefix::decode(&mutated).expect("mutated frame_seq must decode");
        let shift = (0x17 - offset) * 8;
        assert_eq!(dec.frame_seq, prefix.frame_seq ^ (0xA5u64 << shift));
        assert_eq!(dec.lease_epoch, prefix.lease_epoch);
        assert_eq!(dec.profile_id, prefix.profile_id);
        assert_eq!(dec.flags, prefix.flags);
        assert_eq!(dec.payload_len, prefix.payload_len);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
    }

    // 0x18: high byte of profile_id must fail closed.
    {
        let mut mutated = wire;
        mutated[0x18] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadProfile));
    }

    // 0x19: 0x0014 <-> 0x0015 toggles profile_id in isolation; unknown profiles fail closed.
    {
        let mut mutated = wire;
        mutated[0x19] ^= 0x01;
        let dec = AoqPrefix::decode(&mutated).expect("valid profile mutation must decode");
        assert_eq!(dec.profile_id, PROFILE_EU_NATO_HYBRID);
        assert_eq!(dec.lease_epoch, prefix.lease_epoch);
        assert_eq!(dec.frame_seq, prefix.frame_seq);
        assert_eq!(dec.flags, prefix.flags);
        assert_eq!(dec.payload_len, prefix.payload_len);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
    }
    {
        let mut mutated = wire;
        mutated[0x19] ^= 0x02;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadProfile));
    }
}

#[test]
fn encode_is_deterministic_and_full_192b_layout_exact() {
    assert_eq!(AOQ_PREFIX_LEN, 192);

    let fixtures = [
        (
            PROFILE_CNSA2_NSS,
            0x0000u16,
            *b"0000",
            0u32,
            0u64,
            0u64,
            0x01u8,
        ),
        (
            PROFILE_EU_NATO_HYBRID,
            FLAG_KNOWN_MASK,
            *b"US01",
            1_024u32,
            0x0102_0304_0506_0708u64,
            0x1112_1314_1516_1718u64,
            0x20u8,
        ),
        (
            PROFILE_CNSA2_NSS,
            0x0005u16,
            *b"9XYZ",
            AOQ_MAX_PAYLOAD as u32,
            u64::MAX,
            u64::MAX - 1,
            0x80u8,
        ),
    ];

    for (profile_id, flags, gleif_elf, payload_len, lease_epoch, frame_seq, seed) in fixtures {
        let aead_iv = seq_array::<12>(seed);
        let prefix_tag = seq_array::<16>(seed.wrapping_add(12));
        let slab_sha512 = seq_array::<64>(seed.wrapping_add(28));
        let lease_nonce = seq_array::<32>(seed.wrapping_add(92));
        let label_binding = seq_array::<32>(seed.wrapping_add(124));

        let prefix = AoqPrefix {
            profile_id,
            flags,
            gleif_elf,
            payload_len,
            lease_epoch,
            frame_seq,
            aead_iv,
            prefix_tag,
            slab_sha512,
            lease_nonce,
            label_binding,
        };

        let mut wire_a = [0xAAu8; AOQ_PREFIX_LEN];
        let mut wire_b = [0x55u8; AOQ_PREFIX_LEN];
        prefix.encode(&mut wire_a).expect("first encode must succeed");
        prefix.encode(&mut wire_b).expect("second encode must succeed");

        assert_eq!(wire_a, wire_b);
        assert_eq!(aoq_wire::validate_header_ct(&wire_a), 0);

        let mut expected = [0u8; 192];
        expected[0x00..0x04].copy_from_slice(&AOQ_MAGIC);
        expected[0x04..0x08].copy_from_slice(&AOQ_CALVER_BCD.to_be_bytes());
        expected[0x08..0x10].copy_from_slice(&lease_epoch.to_be_bytes());
        expected[0x10..0x18].copy_from_slice(&frame_seq.to_be_bytes());
        expected[0x18..0x1A].copy_from_slice(&profile_id.to_be_bytes());
        expected[0x1A..0x1C].copy_from_slice(&flags.to_be_bytes());
        expected[0x1C..0x20].copy_from_slice(&payload_len.to_be_bytes());
        expected[0x20..0x24].copy_from_slice(&gleif_elf);
        expected[0x24..0x30].copy_from_slice(&aead_iv);
        expected[0x30..0x40].copy_from_slice(&prefix_tag);
        expected[0x40..0x80].copy_from_slice(&slab_sha512);
        expected[0x80..0xA0].copy_from_slice(&lease_nonce);
        expected[0xA0..0xC0].copy_from_slice(&label_binding);
        assert_eq!(wire_a, expected);

        let decoded_a = AoqPrefix::decode(&wire_a).expect("first decode must succeed");
        let decoded_b = AoqPrefix::decode(&wire_b).expect("second decode must succeed");
        assert_eq!(decoded_a, decoded_b);
        assert_eq!(decoded_a, prefix);
    }
}

#[test]
fn encode_decode_preserves_label_binding_tail_bytes() {
    let label_binding = seq_array::<32>(0xC0);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding,
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0xBE], label_binding[30]);
    assert_eq!(wire[0xBF], label_binding[31]);
    assert_eq!(wire[0xBE], 0xDE);
    assert_eq!(wire[0xBF], 0xDF);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.label_binding[30], label_binding[30]);
    assert_eq!(decoded.label_binding[31], label_binding[31]);
    assert_eq!(decoded, prefix);

    for (offset, idx, mask) in [(0xBE, 30usize, 0x55u8), (0xBF, 31usize, 0xA5u8)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated label_binding tail must decode");
        let mut expected_label = label_binding;
        expected_label[idx] ^= mask;
        assert_eq!(dec.label_binding, expected_label);
        assert_eq!(dec.lease_nonce, prefix.lease_nonce);
        assert_eq!(dec.slab_sha512, prefix.slab_sha512);
    }
}

#[test]
fn encode_decode_preserves_label_binding_head_bytes() {
    let label_binding = seq_array::<32>(0xC0);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding,
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0xA0], label_binding[0]);
    assert_eq!(wire[0xA1], label_binding[1]);
    assert_eq!(wire[0xA0], 0xC0);
    assert_eq!(wire[0xA1], 0xC1);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.label_binding[0], label_binding[0]);
    assert_eq!(decoded.label_binding[1], label_binding[1]);
    assert_eq!(decoded, prefix);

    for (offset, idx, mask) in [(0xA0, 0usize, 0x55u8), (0xA1, 1usize, 0xA5u8)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated label_binding head must decode");
        let mut expected_label = label_binding;
        expected_label[idx] ^= mask;
        assert_eq!(dec.label_binding, expected_label);
        assert_eq!(dec.lease_nonce, prefix.lease_nonce);
        assert_eq!(dec.slab_sha512, prefix.slab_sha512);
    }
}

#[test]
fn encode_decode_preserves_lease_nonce_boundary_bytes() {
    let lease_nonce = seq_array::<32>(0xA0);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce,
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x80], lease_nonce[0]);
    assert_eq!(wire[0x9F], lease_nonce[31]);
    assert_eq!(wire[0x80], 0xA0);
    assert_eq!(wire[0x9F], 0xBF);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.lease_nonce[0], lease_nonce[0]);
    assert_eq!(decoded.lease_nonce[31], lease_nonce[31]);
    assert_eq!(decoded, prefix);

    for (offset, idx, mask) in [(0x80, 0usize, 0x55u8), (0x9F, 31usize, 0xA5u8)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated lease_nonce boundary must decode");
        let mut expected_nonce = lease_nonce;
        expected_nonce[idx] ^= mask;
        assert_eq!(dec.lease_nonce, expected_nonce);
        assert_eq!(dec.slab_sha512, prefix.slab_sha512);
        assert_eq!(dec.label_binding, prefix.label_binding);
    }
}

#[test]
fn encode_decode_preserves_slab_sha512_boundary_bytes() {
    let slab_sha512 = seq_array::<64>(0x40);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512,
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x40], slab_sha512[0]);
    assert_eq!(wire[0x7F], slab_sha512[63]);
    assert_eq!(wire[0x40], 0x40);
    assert_eq!(wire[0x7F], 0x7F);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.slab_sha512[0], slab_sha512[0]);
    assert_eq!(decoded.slab_sha512[63], slab_sha512[63]);
    assert_eq!(decoded, prefix);

    for (offset, idx, mask) in [(0x40, 0usize, 0x55u8), (0x7F, 63usize, 0xA5u8)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated slab_sha512 boundary must decode");
        let mut expected_slab = slab_sha512;
        expected_slab[idx] ^= mask;
        assert_eq!(dec.slab_sha512, expected_slab);
        assert_eq!(dec.prefix_tag, prefix.prefix_tag);
        assert_eq!(dec.lease_nonce, prefix.lease_nonce);
    }
}

#[test]
fn encode_decode_preserves_prefix_tag_boundary_bytes() {
    let prefix_tag = seq_array::<16>(0x30);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag,
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x30], prefix_tag[0]);
    assert_eq!(wire[0x3F], prefix_tag[15]);
    assert_eq!(wire[0x30], 0x30);
    assert_eq!(wire[0x3F], 0x3F);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.prefix_tag[0], prefix_tag[0]);
    assert_eq!(decoded.prefix_tag[15], prefix_tag[15]);
    assert_eq!(decoded, prefix);

    for (offset, idx, mask) in [(0x30, 0usize, 0x55u8), (0x3F, 15usize, 0xA5u8)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated prefix_tag boundary must decode");
        let mut expected_tag = prefix_tag;
        expected_tag[idx] ^= mask;
        assert_eq!(dec.prefix_tag, expected_tag);
        assert_eq!(dec.aead_iv, prefix.aead_iv);
        assert_eq!(dec.slab_sha512, prefix.slab_sha512);
    }
}

#[test]
fn encode_decode_preserves_aead_iv_boundary_bytes() {
    let aead_iv = seq_array::<12>(0x24);

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv,
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x24], aead_iv[0]);
    assert_eq!(wire[0x2F], aead_iv[11]);
    assert_eq!(wire[0x24], 0x24);
    assert_eq!(wire[0x2F], 0x2F);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.aead_iv[0], aead_iv[0]);
    assert_eq!(decoded.aead_iv[11], aead_iv[11]);
    assert_eq!(decoded, prefix);

    for (offset, idx, mask) in [(0x24, 0usize, 0x55u8), (0x2F, 11usize, 0xA5u8)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated aead_iv boundary must decode");
        let mut expected_iv = aead_iv;
        expected_iv[idx] ^= mask;
        assert_eq!(dec.aead_iv, expected_iv);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
        assert_eq!(dec.prefix_tag, prefix.prefix_tag);
    }
}

#[test]
fn encode_decode_preserves_gleif_elf_boundary_bytes() {
    let gleif_elf = *b"ABCD";

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf,
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x20], gleif_elf[0]);
    assert_eq!(wire[0x23], gleif_elf[3]);
    assert_eq!(wire[0x20], b'A');
    assert_eq!(wire[0x23], b'D');

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.gleif_elf[0], gleif_elf[0]);
    assert_eq!(decoded.gleif_elf[3], gleif_elf[3]);
    assert_eq!(decoded, prefix);

    for (offset, idx, mask) in [(0x20, 0usize, 0x10u8), (0x23, 3usize, 0x12u8)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated gleif_elf boundary must decode");
        let mut expected_elf = gleif_elf;
        expected_elf[idx] ^= mask;
        assert_eq!(dec.gleif_elf, expected_elf);
        assert_eq!(dec.payload_len, prefix.payload_len);
        assert_eq!(dec.aead_iv, prefix.aead_iv);

        let mut bad = wire;
        bad[offset] ^= 0x20;
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadGleifElf));
    }
}

#[test]
fn encode_decode_preserves_payload_len_boundary_bytes() {
    let payload_len = 0x0000_1234u32;

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x1C], 0x00);
    assert_eq!(wire[0x1F], 0x34);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.payload_len, payload_len);
    assert_eq!(decoded, prefix);

    // 0x1C: mutating MSB pushes payload_len above AOQ_MAX_PAYLOAD (65_536).
    {
        let mut mutated = wire;
        mutated[0x1C] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::PayloadTooLarge));
    }

    // 0x1F: mutating LSB changes payload_len in isolation without disturbing neighbors.
    {
        let mut mutated = wire;
        mutated[0x1F] ^= 0xA5;
        let dec = AoqPrefix::decode(&mutated).expect("mutated payload_len LSB must decode");
        assert_eq!(dec.payload_len, payload_len ^ 0x0000_00A5);
        assert_eq!(dec.flags, prefix.flags);
        assert_eq!(dec.gleif_elf, prefix.gleif_elf);
    }
}

#[test]
fn encode_decode_preserves_flags_boundary_bytes() {
    let flags = 0x0005u16;

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x1A], 0x00);
    assert_eq!(wire[0x1B], 0x05);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.flags, flags);
    assert_eq!(decoded, prefix);

    // 0x1A: mutating MSB sets an unknown flag outside FLAG_KNOWN_MASK.
    {
        let mut mutated = wire;
        mutated[0x1A] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::UnknownFlags));
    }

    // 0x1B: mutating a known bit changes flags in isolation; upper nibble fails closed.
    {
        let mut mutated = wire;
        mutated[0x1B] ^= 0x02;
        let dec = AoqPrefix::decode(&mutated).expect("mutated flags LSB must decode");
        assert_eq!(dec.flags, flags ^ 0x0002);
        assert_eq!(dec.profile_id, prefix.profile_id);
        assert_eq!(dec.payload_len, prefix.payload_len);
    }
    {
        let mut mutated = wire;
        mutated[0x1B] ^= 0x10;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::UnknownFlags));
    }
}

#[test]
fn encode_decode_preserves_profile_id_boundary_bytes() {
    let profile_id = PROFILE_CNSA2_NSS;

    let prefix = AoqPrefix {
        profile_id,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x18], 0x00);
    assert_eq!(wire[0x19], 0x14);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.profile_id, profile_id);
    assert_eq!(decoded, prefix);

    // 0x18: mutating MSB produces an unsupported profile_id and fails closed.
    {
        let mut mutated = wire;
        mutated[0x18] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadProfile));
    }

    // 0x19: toggling LSB switches 0x0014 <-> 0x0015 in isolation; unsupported bits fail closed.
    {
        let mut mutated = wire;
        mutated[0x19] ^= 0x01;
        let dec = AoqPrefix::decode(&mutated).expect("mutated profile_id LSB must decode");
        assert_eq!(dec.profile_id, PROFILE_EU_NATO_HYBRID);
        assert_eq!(dec.frame_seq, prefix.frame_seq);
        assert_eq!(dec.flags, prefix.flags);
    }
    {
        let mut mutated = wire;
        mutated[0x19] ^= 0x02;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadProfile));
    }
}

#[test]
fn encode_decode_preserves_frame_seq_boundary_bytes() {
    let frame_seq = 0x1112_1314_1516_1718u64;

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x10], 0x11);
    assert_eq!(wire[0x17], 0x18);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.frame_seq, frame_seq);
    assert_eq!(decoded, prefix);

    for (offset, mask, shift) in [(0x10, 0x55u8, 56u32), (0x17, 0xA5u8, 0u32)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated frame_seq boundary must decode");
        assert_eq!(dec.frame_seq, frame_seq ^ ((mask as u64) << shift));
        assert_eq!(dec.lease_epoch, prefix.lease_epoch);
        assert_eq!(dec.profile_id, prefix.profile_id);
    }
}

#[test]
fn encode_decode_preserves_lease_epoch_boundary_bytes() {
    let lease_epoch = 0x0102_0304_0506_0708u64;

    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x08], 0x01);
    assert_eq!(wire[0x0F], 0x08);

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded.lease_epoch, lease_epoch);
    assert_eq!(decoded, prefix);

    for (offset, mask, shift) in [(0x08, 0x55u8, 56u32), (0x0F, 0xA5u8, 0u32)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        let dec = AoqPrefix::decode(&mutated).expect("mutated lease_epoch boundary must decode");
        assert_eq!(dec.lease_epoch, lease_epoch ^ ((mask as u64) << shift));
        assert_eq!(dec.frame_seq, prefix.frame_seq);
        assert_eq!(dec.profile_id, prefix.profile_id);
    }
}

#[test]
fn encode_decode_preserves_calver_boundary_bytes() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(wire[0x04], 0x26);
    assert_eq!(wire[0x07], 0x00);
    assert_eq!(&wire[0x04..0x08], &AOQ_CALVER_BCD.to_be_bytes());

    let decoded = AoqPrefix::decode(&wire).expect("encoded prefix must decode");
    assert_eq!(decoded, prefix);
    assert_eq!(aoq_wire::validate_header_ct(&wire), 0);

    // 0x04 and 0x07: mutating either calver boundary byte must fail closed.
    for (offset, mask) in [(0x04, 0x01u8), (0x07, 0x01u8)] {
        let mut mutated = wire;
        mutated[offset] ^= mask;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadCalver));
        assert_eq!(aoq_wire::validate_header_ct(&mutated), 0xE812);
    }
}

#[test]
fn encode_decode_preserves_magic_boundary_bytes() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    assert_eq!(&wire[0x00..0x04], b"AOQ\0");
    assert_eq!(AoqPrefix::decode(&wire), Ok(prefix));
    assert_eq!(aoq_wire::validate_header_ct(&wire), 0);

    // 0x00 and 0x03: mutating either magic boundary byte must fail closed.
    for offset in [0x00usize, 0x03usize] {
        let mut mutated = wire;
        mutated[offset] ^= 0x01;
        assert_eq!(AoqPrefix::decode(&mutated), Err(WireError::BadMagic));
        assert_eq!(aoq_wire::validate_header_ct(&mutated), 0xE812);
    }
}

#[test]
fn aoq_prefix_field_spans_tile_192_bytes_without_gaps() {
    let spans: &[(usize, usize)] = &[
        (0x00, 0x04), // magic: [u8; 4]
        (0x04, 0x08), // calver: u32 BE
        (0x08, 0x10), // lease_epoch: u64 BE
        (0x10, 0x18), // frame_seq: u64 BE
        (0x18, 0x1A), // profile_id: u16 BE
        (0x1A, 0x1C), // flags: u16 BE
        (0x1C, 0x20), // payload_len: u32 BE
        (0x20, 0x24), // gleif_elf: [u8; 4]
        (0x24, 0x30), // aead_iv: [u8; 12]
        (0x30, 0x40), // prefix_tag: [u8; 16]
        (0x40, 0x80), // slab_sha512: [u8; 64]
        (0x80, 0xA0), // lease_nonce: [u8; 32]
        (0xA0, 0xC0), // label_binding: [u8; 32]
    ];

    assert_eq!(spans[0].0, 0);
    for pair in spans.windows(2) {
        assert_eq!(pair[1].0, pair[0].1);
    }
    assert_eq!(spans[spans.len() - 1].1, AOQ_PREFIX_LEN);
    assert_eq!(AOQ_PREFIX_LEN, 192);
}

#[test]
fn aoq_prefix_round_trip_min_and_max_payload_len() {
    for payload_len in [0u32, AOQ_MAX_PAYLOAD as u32] {
        let prefix = AoqPrefix {
            profile_id: PROFILE_CNSA2_NSS,
            flags: 0x0001,
            gleif_elf: *b"US01",
            payload_len,
            lease_epoch: 0x0102_0304_0506_0708,
            frame_seq: 0x1112_1314_1516_1718,
            aead_iv: [0xAA; 12],
            prefix_tag: [0xBB; 16],
            slab_sha512: [0xEE; 64],
            lease_nonce: [0xCC; 32],
            label_binding: [0xDD; 32],
        };

        let mut wire = [0u8; AOQ_PREFIX_LEN];
        prefix.encode(&mut wire).expect("valid prefix must encode");

        assert_eq!(&wire[0x1C..0x20], &payload_len.to_be_bytes());
        assert_eq!(AoqPrefix::decode(&wire), Ok(prefix));
        assert_eq!(aoq_wire::validate_header_ct(&wire), 0);
    }
}

#[test]
fn aoq_prefix_payload_len_over_max_rejected() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    wire[0x1C..0x20].copy_from_slice(&(AOQ_MAX_PAYLOAD as u32 + 1).to_be_bytes());
    assert_eq!(AoqPrefix::decode(&wire), Err(WireError::PayloadTooLarge));
    assert_eq!(aoq_wire::validate_header_ct(&wire), 0xE812);
}

#[test]
fn aoq_prefix_gleif_elf_non_alnum_rejected() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    wire[0x20..0x24].copy_from_slice(b"AB-D");
    assert_eq!(AoqPrefix::decode(&wire), Err(WireError::BadGleifElf));
    assert_eq!(aoq_wire::validate_header_ct(&wire), 0xE812);
}

#[test]
fn aoq_prefix_gleif_elf_alnum_upper_accepted() {
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut wire = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut wire).expect("valid prefix must encode");

    for elf in [*b"0Z9A", *b"AB1D"] {
        wire[0x20..0x24].copy_from_slice(&elf);
        let decoded = AoqPrefix::decode(&wire).expect("valid ISO 20275 gleif_elf must decode");
        assert_eq!(decoded.gleif_elf, elf);
        assert_eq!(aoq_wire::validate_header_ct(&wire), 0);
    }
}

#[test]
fn aoq_prefix_validate_header_ct_accepts_both_profiles() {
    for profile_id in [PROFILE_CNSA2_NSS, PROFILE_EU_NATO_HYBRID] {
        let prefix = AoqPrefix {
            profile_id,
            flags: 0x0001,
            gleif_elf: *b"US01",
            payload_len: 64,
            lease_epoch: 0x0102_0304_0506_0708,
            frame_seq: 0x1112_1314_1516_1718,
            aead_iv: [0xAA; 12],
            prefix_tag: [0xBB; 16],
            slab_sha512: [0xEE; 64],
            lease_nonce: [0xCC; 32],
            label_binding: [0xDD; 32],
        };

        let mut wire = [0u8; AOQ_PREFIX_LEN];
        prefix.encode(&mut wire).expect("valid prefix must encode");

        let decoded = AoqPrefix::decode(&wire).expect("valid profile must decode");
        assert_eq!(decoded.profile_id, profile_id);
        assert_eq!(aoq_wire::validate_header_ct(&wire), 0);
    }
}

#[test]
fn aoq_prefix_all_64_single_bits_of_frame_seq_round_trip() {
    let orig_seq = 0x1112_1314_1516_1718u64;
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: orig_seq,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut base = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut base).expect("valid prefix must encode");

    for bit in 0..64usize {
        let mut wire = base;
        wire[0x10 + (bit / 8)] ^= 1u8 << (7 - (bit % 8));
        let decoded = AoqPrefix::decode(&wire).expect("single-bit frame_seq flip must decode");
        assert_eq!(decoded.frame_seq, orig_seq ^ (1u64 << (63 - bit)));
        assert_eq!(aoq_wire::validate_header_ct(&wire), 0);
    }
}

#[test]
fn aoq_prefix_all_128_single_bits_of_prefix_tag_round_trip() {
    let orig_tag = seq_array::<16>(0x40);
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: orig_tag,
        slab_sha512: [0xEE; 64],
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut base = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut base).expect("valid prefix must encode");

    for bit in 0..128usize {
        let idx = bit / 8;
        let mask = 1u8 << (bit % 8);
        let mut wire = base;
        wire[0x30 + idx] ^= mask;
        let decoded = AoqPrefix::decode(&wire).expect("single-bit prefix_tag flip must decode");
        assert_eq!(decoded.prefix_tag[idx], orig_tag[idx] ^ mask);
        for other in 0..16usize {
            if other != idx {
                assert_eq!(decoded.prefix_tag[other], orig_tag[other]);
            }
        }
        assert_eq!(aoq_wire::validate_header_ct(&wire), 0);
    }
}

#[test]
fn aoq_prefix_slab_sha512_first_half_256_single_bits_round_trip() {
    let orig_slab = seq_array::<64>(0x40);
    let prefix = AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"US01",
        payload_len: 64,
        lease_epoch: 0x0102_0304_0506_0708,
        frame_seq: 0x1112_1314_1516_1718,
        aead_iv: [0xAA; 12],
        prefix_tag: [0xBB; 16],
        slab_sha512: orig_slab,
        lease_nonce: [0xCC; 32],
        label_binding: [0xDD; 32],
    };

    let mut base = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut base).expect("valid prefix must encode");

    for bit in 0..256usize {
        let idx = bit / 8;
        let mask = 1u8 << (bit % 8);
        let mut wire = base;
        wire[0x40 + idx] ^= mask;
        let decoded = AoqPrefix::decode(&wire).expect("single-bit slab_sha512 flip must decode");
        assert_eq!(decoded.slab_sha512[idx], orig_slab[idx] ^ mask);
        for other in 0..64usize {
            if other != idx {
                assert_eq!(decoded.slab_sha512[other], orig_slab[other]);
            }
        }
        assert_eq!(decoded.profile_id, prefix.profile_id);
        assert_eq!(decoded.flags, prefix.flags);
        assert_eq!(decoded.gleif_elf, prefix.gleif_elf);
        assert_eq!(decoded.payload_len, prefix.payload_len);
        assert_eq!(decoded.lease_epoch, prefix.lease_epoch);
        assert_eq!(decoded.frame_seq, prefix.frame_seq);
        assert_eq!(decoded.aead_iv, prefix.aead_iv);
        assert_eq!(decoded.prefix_tag, prefix.prefix_tag);
        assert_eq!(decoded.lease_nonce, prefix.lease_nonce);
        assert_eq!(decoded.label_binding, prefix.label_binding);
        assert_eq!(aoq_wire::validate_header_ct(&wire), 0);
    }
}
