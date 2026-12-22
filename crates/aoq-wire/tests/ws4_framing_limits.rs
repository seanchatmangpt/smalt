#![forbid(unsafe_code)]

use aoq_wire::{
    AoqPrefix, WireError, AOQ_MAX_PAYLOAD, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS,
};

const WS4_MAX_PAYLOAD_FRAMES: usize = 256;
const WS4_TOTAL_PAYLOAD_BYTES: usize = 16_777_216;
const WS4_HEADER_FRAME_COUNT: usize = 257;
const WS4_TOTAL_HEADER_BYTES: usize = 49_344;

fn sample_prefix(payload_len: u32) -> AoqPrefix {
    AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"ABCD",
        payload_len,
        lease_epoch: 1,
        frame_seq: 1,
        aead_iv: [0x11; 12],
        prefix_tag: [0x22; 16],
        slab_sha512: [0x33; 64],
        lease_nonce: [0x44; 32],
        label_binding: [0x55; 32],
    }
}

#[test]
fn ws4_framing_limits_payload_and_header_overhead() {
    assert_eq!(AOQ_MAX_PAYLOAD, 65_536);
    assert_eq!(AOQ_PREFIX_LEN, 192);
    assert_eq!(
        WS4_MAX_PAYLOAD_FRAMES * AOQ_MAX_PAYLOAD,
        WS4_TOTAL_PAYLOAD_BYTES
    );
    assert_eq!(
        WS4_HEADER_FRAME_COUNT * AOQ_PREFIX_LEN,
        WS4_TOTAL_HEADER_BYTES
    );

    // Positive check: max payload frame encodes, decodes, and aligns to 1024 x 64 B morsels.
    let ok_prefix = sample_prefix(AOQ_MAX_PAYLOAD as u32);
    let mut buf = [0u8; AOQ_PREFIX_LEN];
    ok_prefix.encode(&mut buf).unwrap();
    assert_eq!(AoqPrefix::decode(&buf).unwrap(), ok_prefix);
    assert_eq!(AoqPrefix::check_alignment(AOQ_MAX_PAYLOAD, 0), Ok(1_024));

    // Red witness: one byte over AOQ_MAX_PAYLOAD fails closed on encode, decode, and alignment.
    let bad_prefix = sample_prefix((AOQ_MAX_PAYLOAD + 1) as u32);
    let mut bad_out = [0u8; AOQ_PREFIX_LEN];
    assert_eq!(
        bad_prefix.encode(&mut bad_out),
        Err(WireError::PayloadTooLarge)
    );

    let mut bad_wire = buf;
    bad_wire[28..32].copy_from_slice(&((AOQ_MAX_PAYLOAD + 1) as u32).to_be_bytes());
    assert_eq!(
        AoqPrefix::decode(&bad_wire),
        Err(WireError::PayloadTooLarge)
    );
    assert_eq!(
        AoqPrefix::check_alignment(AOQ_MAX_PAYLOAD + 1, 63),
        Err(WireError::BadAlignment)
    );
}
