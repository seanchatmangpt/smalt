use aoq_wire::{
    AoqPrefix, WireError, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS,
};
use std::fs;
use std::path::Path;

fn canonical_sample() -> AoqPrefix {
    AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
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
fn aoq_26_12_21_golden_fixture_roundtrip_and_tamper() {
    let sample = canonical_sample();
    let mut buf = [0u8; AOQ_PREFIX_LEN];
    sample.encode(&mut buf).expect("encode canonical sample");

    let mut hex = String::with_capacity(AOQ_PREFIX_LEN * 2 + 1);
    for b in &buf {
        hex.push_str(&format!("{:02X}", b));
    }
    hex.push('\n');
    assert_eq!(hex.len(), 385);

    let golden_path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../test/data/aoq_26_12_21_golden.hex");

    if !golden_path.exists() {
        fs::write(&golden_path, &hex).expect("write golden hex");
    }
    let on_disk = fs::read_to_string(&golden_path).expect("read golden hex");
    assert_eq!(on_disk.len(), 385);
    assert_eq!(on_disk, hex);

    assert_eq!(AoqPrefix::decode(&buf), Ok(sample));

    // Red witness flips on structural fields
    let mut bad = buf;
    bad[0] ^= 0x01;
    assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadMagic));

    let mut bad = buf;
    bad[4] ^= 0x01;
    assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadCalver));

    let mut bad = buf;
    bad[25] ^= 0x02;
    assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadProfile));

    let mut bad = buf;
    bad[26] ^= 0x80;
    assert_eq!(AoqPrefix::decode(&bad), Err(WireError::UnknownFlags));

    let mut bad = buf;
    bad[28] = 0xFF;
    assert_eq!(AoqPrefix::decode(&bad), Err(WireError::PayloadTooLarge));

    let mut bad = buf;
    bad[32] = b'a';
    assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadGleifElf));
}
