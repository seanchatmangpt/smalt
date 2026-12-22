use aoq_wire::{
    AoqPrefix, WireError, AOQ_MAX_PAYLOAD, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS,
    PROFILE_EU_NATO_HYBRID,
};

const GOLDEN_HEX: &str = include_str!("../../../test/data/aoq_26_12_21_golden.hex");

fn decode_hex_192(s: &str) -> [u8; AOQ_PREFIX_LEN] {
    let trimmed = s.trim();
    assert_eq!(
        trimmed.len(),
        AOQ_PREFIX_LEN * 2,
        "golden hex must encode exactly 192 bytes"
    );
    let mut out = [0u8; AOQ_PREFIX_LEN];
    let raw = trimmed.as_bytes();
    for i in 0..AOQ_PREFIX_LEN {
        let hi = hex_nibble(raw[i * 2]);
        let lo = hex_nibble(raw[i * 2 + 1]);
        out[i] = (hi << 4) | lo;
    }
    out
}

fn hex_nibble(b: u8) -> u8 {
    match b {
        b'0'..=b'9' => b - b'0',
        b'a'..=b'f' => b - b'a' + 10,
        b'A'..=b'F' => b - b'A' + 10,
        other => panic!("invalid hex byte: 0x{other:02X}"),
    }
}

#[test]
fn golden_192b_byte_for_byte_parity() {
    let golden = decode_hex_192(GOLDEN_HEX);
    let decoded = AoqPrefix::decode(&golden).expect("golden 192 B prefix must decode");

    assert_eq!(decoded.profile_id, PROFILE_CNSA2_NSS);
    assert_eq!(decoded.flags, 0x0001);
    assert_eq!(decoded.gleif_elf, *b"ABCD");
    assert_eq!(decoded.payload_len, 64);
    assert_eq!(decoded.lease_epoch, 1);
    assert_eq!(decoded.frame_seq, 42);
    assert_eq!(decoded.aead_iv, [0x11; 12]);
    assert_eq!(decoded.prefix_tag, [0x22; 16]);
    assert_eq!(decoded.slab_sha512, [0x33; 64]);
    assert_eq!(decoded.lease_nonce, [0x44; 32]);
    assert_eq!(decoded.label_binding, [0x55; 32]);

    let mut reencoded = [0u8; AOQ_PREFIX_LEN];
    decoded
        .encode(&mut reencoded)
        .expect("decoded golden prefix must re-encode");
    assert_eq!(reencoded, golden);
}

#[test]
fn profile_separation_0x0014_and_0x0015() {
    assert_eq!(PROFILE_CNSA2_NSS, 0x0014);
    assert_eq!(PROFILE_EU_NATO_HYBRID, 0x0015);
    assert_ne!(PROFILE_CNSA2_NSS, PROFILE_EU_NATO_HYBRID);

    let golden = decode_hex_192(GOLDEN_HEX);
    let mut cnsa = AoqPrefix::decode(&golden).expect("golden prefix must decode");
    let mut hybrid = cnsa;
    hybrid.profile_id = PROFILE_EU_NATO_HYBRID;

    let mut buf_cnsa = [0u8; AOQ_PREFIX_LEN];
    let mut buf_hybrid = [0u8; AOQ_PREFIX_LEN];
    cnsa.encode(&mut buf_cnsa).expect("0x0014 must encode");
    hybrid.encode(&mut buf_hybrid).expect("0x0015 must encode");

    assert_eq!(&buf_cnsa[24..26], &0x0014u16.to_be_bytes());
    assert_eq!(&buf_hybrid[24..26], &0x0015u16.to_be_bytes());
    assert_ne!(buf_cnsa, buf_hybrid);

    assert_eq!(AoqPrefix::decode(&buf_cnsa).unwrap().profile_id, 0x0014);
    assert_eq!(AoqPrefix::decode(&buf_hybrid).unwrap().profile_id, 0x0015);

    // Red witnesses: adjacent/unknown profile IDs must fail closed
    for invalid in [0x0000u16, 0x0013, 0x0016, 0xFFFF] {
        cnsa.profile_id = invalid;
        let mut out = [0u8; AOQ_PREFIX_LEN];
        assert_eq!(cnsa.encode(&mut out), Err(WireError::BadProfile));

        let mut bad = buf_cnsa;
        bad[24..26].copy_from_slice(&invalid.to_be_bytes());
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadProfile));
    }
}

#[test]
fn w_s4_payload_math_256_by_65536() {
    assert_eq!(AOQ_MAX_PAYLOAD, 65_536);
    assert_eq!(256usize * AOQ_MAX_PAYLOAD, 16_777_216);
    assert_eq!(AoqPrefix::check_alignment(AOQ_MAX_PAYLOAD, 0), Ok(1024));
    assert_eq!(
        AoqPrefix::check_alignment(AOQ_MAX_PAYLOAD + 1, 0),
        Err(WireError::BadAlignment)
    );
}
