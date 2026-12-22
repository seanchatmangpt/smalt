use aoq_wire::{AoqPrefix, WireError, AOQ_CALVER_BCD, AOQ_MAGIC, AOQ_PREFIX_LEN};

const AOQ_26_12_21_GOLDEN_HEX: &str = include_str!("../../../test/data/aoq_26_12_21_golden.hex");
const AOQ_V3_GOLDEN_HEX: &str = include_str!("../../../test/data/aoq_v3_golden.hex");

const AOQ_26_12_21_GOLDEN_FILE_LEN: usize = 385;
const AOQ_V3_GOLDEN_FILE_LEN: usize = 131;

fn decode_hex(input: &str) -> Vec<u8> {
    let trimmed = input.trim();
    assert!(
        trimmed.len() % 2 == 0,
        "hex input length must be even, got {}",
        trimmed.len()
    );
    let mut out = Vec::with_capacity(trimmed.len() / 2);
    let bytes = trimmed.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let hi = hex_nibble(bytes[i]);
        let lo = hex_nibble(bytes[i + 1]);
        out.push((hi << 4) | lo);
        i += 2;
    }
    out
}

fn hex_nibble(b: u8) -> u8 {
    match b {
        b'0'..=b'9' => b - b'0',
        b'a'..=b'f' => b - b'a' + 10,
        b'A'..=b'F' => b - b'A' + 10,
        _ => panic!("invalid hex byte: 0x{b:02X}"),
    }
}

#[test]
fn golden_file_byte_lengths_match_contract() {
    assert_eq!(AOQ_26_12_21_GOLDEN_HEX.len(), AOQ_26_12_21_GOLDEN_FILE_LEN);
    assert_eq!(AOQ_V3_GOLDEN_HEX.len(), AOQ_V3_GOLDEN_FILE_LEN);
}

#[test]
fn aoq_26_12_21_golden_decodes_with_expected_magic_and_calver() {
    let raw = decode_hex(AOQ_26_12_21_GOLDEN_HEX);
    assert_eq!(raw.len(), AOQ_PREFIX_LEN);
    assert_eq!(&raw[0..4], &AOQ_MAGIC);

    let calver = u32::from_be_bytes([raw[4], raw[5], raw[6], raw[7]]);
    assert_eq!(calver, AOQ_CALVER_BCD);

    let decoded = AoqPrefix::decode(&raw).expect("aoq_26_12_21_golden.hex must decode cleanly");
    assert_eq!(decoded.profile_id, 0x0014);
    assert_eq!(decoded.flags, 0x0001);
    assert_eq!(decoded.payload_len, 64);
    assert_eq!(&decoded.gleif_elf, b"ABCD");
    assert_eq!(decoded.lease_epoch, 1);
    assert_eq!(decoded.frame_seq, 42);
}

#[test]
fn aoq_v3_golden_is_rejected_by_v26_12_21_decoder() {
    let raw = decode_hex(AOQ_V3_GOLDEN_HEX);
    assert_eq!(raw.len(), 65);
    assert_eq!(AoqPrefix::decode(&raw), Err(WireError::Truncated));
}
