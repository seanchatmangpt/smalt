//! P22: Migration, PMTUD & CalVer skew torture tests for `aoq-wire`.
//!
//! Verifies:
//! - RFC 9000 `1,200 B` minimum initial datagram framing with 192 B `AoqPrefix`.
//! - `1,350 B` no-fragmentation UDP payload framing (192 B prefix + 1,158 B payload).
//! - CalVer skew rejection (`0x2612_2000` and `0x2612_2200` -> `Err(WireError::BadCalver)`, zero panic).

use aoq_wire::{
    AoqPrefix, WireError, AOQ_CALVER_BCD, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS,
    PROFILE_EU_NATO_HYBRID,
};

const QUIC_MIN_INITIAL_DATAGRAM: usize = 1_200;
const NO_FRAG_DATAGRAM_CAP: usize = 1_350;

fn sample_prefix(profile_id: u16, payload_len: u32) -> AoqPrefix {
    AoqPrefix {
        profile_id,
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
    }
}

#[test]
fn min_initial_datagram_1200_bytes() {
    let payload_len = QUIC_MIN_INITIAL_DATAGRAM - AOQ_PREFIX_LEN; // 1,008 B
    let prefix = sample_prefix(PROFILE_CNSA2_NSS, payload_len as u32);

    let mut datagram = [0u8; QUIC_MIN_INITIAL_DATAGRAM];
    let header: &mut [u8; AOQ_PREFIX_LEN] = (&mut datagram[..AOQ_PREFIX_LEN]).try_into().unwrap();
    prefix.encode(header).unwrap();

    let decoded = AoqPrefix::decode(&datagram).unwrap();
    assert_eq!(decoded, prefix);
    assert_eq!(AOQ_PREFIX_LEN + decoded.payload_len as usize, QUIC_MIN_INITIAL_DATAGRAM);
    // 1,008 + 16 pad = 1,024 = 16 * 64 B morsels
    assert_eq!(AoqPrefix::check_alignment(payload_len, 16), Ok(16));
}

#[test]
fn no_fragmentation_framing_1350_bytes() {
    let payload_len = NO_FRAG_DATAGRAM_CAP - AOQ_PREFIX_LEN; // 1,158 B
    let prefix = sample_prefix(PROFILE_EU_NATO_HYBRID, payload_len as u32);

    let mut datagram = [0u8; NO_FRAG_DATAGRAM_CAP];
    let header: &mut [u8; AOQ_PREFIX_LEN] = (&mut datagram[..AOQ_PREFIX_LEN]).try_into().unwrap();
    prefix.encode(header).unwrap();

    let decoded = AoqPrefix::decode(&datagram).unwrap();
    assert_eq!(decoded, prefix);
    assert_eq!(AOQ_PREFIX_LEN + decoded.payload_len as usize, NO_FRAG_DATAGRAM_CAP);
    // 1,158 + 58 pad = 1,216 = 19 * 64 B morsels
    assert_eq!(AoqPrefix::check_alignment(payload_len, 58), Ok(19));

    // Truncated prefix must fail with typed error, never panic.
    assert_eq!(AoqPrefix::decode(&datagram[..AOQ_PREFIX_LEN - 1]), Err(WireError::Truncated));
}

#[test]
fn calver_skew_rejected_with_typed_error() {
    let prefix = sample_prefix(PROFILE_CNSA2_NSS, 64);
    let mut buf = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut buf).unwrap();

    // Baseline canonical CalVer succeeds.
    assert_eq!(
        u32::from_be_bytes([buf[4], buf[5], buf[6], buf[7]]),
        AOQ_CALVER_BCD
    );
    assert_eq!(AoqPrefix::decode(&buf), Ok(prefix));

    for skewed in [0x2612_2000u32, 0x2612_2200u32] {
        let mut tampered = buf;
        tampered[4..8].copy_from_slice(&skewed.to_be_bytes());
        assert_eq!(AoqPrefix::decode(&tampered), Err(WireError::BadCalver));
    }
}
