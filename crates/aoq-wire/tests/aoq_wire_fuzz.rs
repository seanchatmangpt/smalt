#![forbid(unsafe_code)]

//! Standalone deterministic fuzz harness for `aoq-wire` (Lane P07).
//!
//! Runs exhaustive boundary vectors and >= 1,000,000 PRNG-seeded mutated frames
//! against `AoqPrefix::decode`, `AoqPrefix::encode`, and `AoqPrefix::check_alignment`.

use aoq_wire::{
    AoqPrefix, WireError, AOQ_CALVER_BCD, AOQ_MAGIC, AOQ_MAX_PAYLOAD, AOQ_PREFIX_LEN,
    FLAG_KNOWN_MASK, PROFILE_CNSA2_NSS, PROFILE_EU_NATO_HYBRID,
};

const FUZZ_ITERATIONS: usize = 1_200_000;
const PRNG_SEED: u64 = 0x2612_2100_A00C_F022;

struct SplitMix64 {
    state: u64,
}

impl SplitMix64 {
    fn new(seed: u64) -> Self {
        Self { state: seed }
    }

    #[inline]
    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    #[inline]
    fn next_usize(&mut self, bound: usize) -> usize {
        (self.next_u64() as usize) % bound
    }

    #[inline]
    fn fill_bytes(&mut self, buf: &mut [u8]) {
        let mut i = 0;
        while i + 8 <= buf.len() {
            buf[i..i + 8].copy_from_slice(&self.next_u64().to_le_bytes());
            i += 8;
        }
        if i < buf.len() {
            let tail = self.next_u64().to_le_bytes();
            let rem = buf.len() - i;
            buf[i..].copy_from_slice(&tail[..rem]);
        }
    }
}

fn sample_valid() -> AoqPrefix {
    AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0003,
        gleif_elf: *b"Z9K2",
        payload_len: 1024,
        lease_epoch: 7,
        frame_seq: 42,
        aead_iv: [0x11; 12],
        prefix_tag: [0x22; 16],
        slab_sha512: [0x33; 64],
        lease_nonce: [0x44; 32],
        label_binding: [0x55; 32],
    }
}

fn valid_frame() -> [u8; AOQ_PREFIX_LEN] {
    let mut buf = [0u8; AOQ_PREFIX_LEN];
    sample_valid().encode(&mut buf).expect("sample must encode");
    buf
}

fn is_valid_elf_byte(b: u8) -> bool {
    matches!(b, b'A'..=b'Z' | b'0'..=b'9')
}

/// Independent validation oracle returning the exact expected `WireError`
/// when `bytes` violates the AoQ v26.12.21 192 B prefix contract.
fn oracle_error(bytes: &[u8]) -> Option<WireError> {
    if bytes.len() < AOQ_PREFIX_LEN {
        return Some(WireError::Truncated);
    }
    if bytes[0..4] != AOQ_MAGIC {
        return Some(WireError::BadMagic);
    }
    let calver = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
    if calver != AOQ_CALVER_BCD {
        return Some(WireError::BadCalver);
    }
    let profile_id = u16::from_be_bytes([bytes[24], bytes[25]]);
    if profile_id != PROFILE_CNSA2_NSS && profile_id != PROFILE_EU_NATO_HYBRID {
        return Some(WireError::BadProfile);
    }
    let flags = u16::from_be_bytes([bytes[26], bytes[27]]);
    if (flags & !FLAG_KNOWN_MASK) != 0 {
        return Some(WireError::UnknownFlags);
    }
    let payload_len = u32::from_be_bytes([bytes[28], bytes[29], bytes[30], bytes[31]]) as usize;
    if payload_len > AOQ_MAX_PAYLOAD {
        return Some(WireError::PayloadTooLarge);
    }
    if !bytes[32..36].iter().copied().all(is_valid_elf_byte) {
        return Some(WireError::BadGleifElf);
    }
    None
}

fn assert_matches_oracle(bytes: &[u8], context: &str) {
    let actual = AoqPrefix::decode(bytes);
    match (oracle_error(bytes), actual) {
        (Some(expected_err), Err(got_err)) => {
            assert_eq!(got_err, expected_err, "error mismatch at {context}");
        }
        (Some(expected_err), Ok(_)) => {
            panic!("WRONG ACCEPT at {context}: expected {expected_err:?}");
        }
        (None, Err(got_err)) => {
            panic!("WRONG REJECT at {context}: unexpected {got_err:?}");
        }
        (None, Ok(decoded)) => {
            let mut reencoded = [0u8; AOQ_PREFIX_LEN];
            decoded
                .encode(&mut reencoded)
                .expect("decoded prefix must re-encode");
            assert_eq!(
                &reencoded[..],
                &bytes[..AOQ_PREFIX_LEN],
                "roundtrip mismatch at {context}"
            );
        }
    }
}

#[test]
fn exhaustive_boundary_vectors() {
    let base = valid_frame();

    // 1. Truncations 0..192 B (and valid trailing-byte lengths 192..=256 B)
    for len in 0..AOQ_PREFIX_LEN {
        assert_eq!(
            AoqPrefix::decode(&base[..len]),
            Err(WireError::Truncated),
            "truncation len={len} must fail"
        );
    }
    let mut padded = [0u8; 256];
    padded[..AOQ_PREFIX_LEN].copy_from_slice(&base);
    for len in AOQ_PREFIX_LEN..=256 {
        assert_matches_oracle(&padded[..len], "trailing-bytes");
    }

    // 2. payload_len boundaries
    let valid_payload_lens: [u32; 6] = [0, 1, 63, 64, 65_535, 65_536];
    for plen in valid_payload_lens {
        let mut buf = base;
        buf[28..32].copy_from_slice(&plen.to_be_bytes());
        assert_matches_oracle(&buf, "valid payload_len");
    }
    let invalid_payload_lens: [u32; 4] = [65_537, 65_600, 131_072, u32::MAX];
    for plen in invalid_payload_lens {
        let mut buf = base;
        buf[28..32].copy_from_slice(&plen.to_be_bytes());
        assert_eq!(
            AoqPrefix::decode(&buf),
            Err(WireError::PayloadTooLarge),
            "payload_len={plen} must fail"
        );
    }

    // 3. Exhaustive flags 0..=u16::MAX (reserved flags check)
    for flag in 0..=u16::MAX {
        let mut buf = base;
        buf[26..28].copy_from_slice(&flag.to_be_bytes());
        if (flag & !FLAG_KNOWN_MASK) == 0 {
            assert_matches_oracle(&buf, "valid flag");
        } else {
            assert_eq!(
                AoqPrefix::decode(&buf),
                Err(WireError::UnknownFlags),
                "reserved flag=0x{flag:04X} must fail"
            );
        }
    }

    // 4. Invalid magics including 1QOA and AOQ1 + single-bit flips
    let bad_magics: [[u8; 4]; 6] = [*b"1QOA", *b"AOQ1", *b"aoq\0", *b"AOQ ", *b"\0\0\0\0", [0xFF; 4]];
    for magic in bad_magics {
        let mut buf = base;
        buf[0..4].copy_from_slice(&magic);
        assert_eq!(
            AoqPrefix::decode(&buf),
            Err(WireError::BadMagic),
            "bad magic={magic:?} must fail"
        );
    }
    for byte_idx in 0..4 {
        for bit in 0..8 {
            let mut buf = base;
            buf[byte_idx] ^= 1 << bit;
            assert_eq!(AoqPrefix::decode(&buf), Err(WireError::BadMagic));
        }
    }

    // 5. Invalid CalVer values + single-bit flips
    let bad_calvers: [u32; 7] = [
        0x0000_0000,
        0x2612_2000,
        0x2612_2200,
        0x2611_2100,
        0x2512_2100,
        0x2612_2101,
        0xFFFF_FFFF,
    ];
    for calver in bad_calvers {
        let mut buf = base;
        buf[4..8].copy_from_slice(&calver.to_be_bytes());
        assert_eq!(
            AoqPrefix::decode(&buf),
            Err(WireError::BadCalver),
            "bad calver=0x{calver:08X} must fail"
        );
    }
    for bit in 0..32 {
        let mut buf = base;
        let flipped = AOQ_CALVER_BCD ^ (1u32 << bit);
        buf[4..8].copy_from_slice(&flipped.to_be_bytes());
        assert_eq!(AoqPrefix::decode(&buf), Err(WireError::BadCalver));
    }

    // 6. Exhaustive single-byte sweep for gleif_elf (including all non-ASCII 0x80..=0xFF)
    for pos in 0..4 {
        for b in 0u8..=u8::MAX {
            let mut buf = base;
            buf[32 + pos] = b;
            if is_valid_elf_byte(b) {
                assert_matches_oracle(&buf, "valid gleif_elf");
            } else {
                assert_eq!(
                    AoqPrefix::decode(&buf),
                    Err(WireError::BadGleifElf),
                    "invalid gleif_elf byte=0x{b:02X} at pos={pos} must fail"
                );
            }
        }
    }

    // 7. Exhaustive profile_id 0..=u16::MAX
    for pid in 0..=u16::MAX {
        let mut buf = base;
        buf[24..26].copy_from_slice(&pid.to_be_bytes());
        if pid == PROFILE_CNSA2_NSS || pid == PROFILE_EU_NATO_HYBRID {
            assert_matches_oracle(&buf, "valid profile_id");
        } else {
            assert_eq!(
                AoqPrefix::decode(&buf),
                Err(WireError::BadProfile),
                "invalid profile_id=0x{pid:04X} must fail"
            );
        }
    }

    // 8. check_alignment boundaries
    assert_eq!(AoqPrefix::check_alignment(0, 0), Ok(0));
    assert_eq!(AoqPrefix::check_alignment(1, 63), Ok(1));
    assert_eq!(AoqPrefix::check_alignment(65_536, 0), Ok(1024));
    assert_eq!(AoqPrefix::check_alignment(1, 0), Err(WireError::BadAlignment));
    assert_eq!(
        AoqPrefix::check_alignment(65_537, 63),
        Err(WireError::BadAlignment)
    );
    assert_eq!(
        AoqPrefix::check_alignment(usize::MAX, 1),
        Err(WireError::BadAlignment)
    );
}

#[test]
fn deterministic_prng_fuzz_over_one_million_frames() {
    let base = valid_frame();
    let mut rng = SplitMix64::new(PRNG_SEED);
    let mut scratch = [0u8; 224];
    let mut accepts = 0usize;
    let mut rejects = 0usize;

    for i in 0..FUZZ_ITERATIONS {
        let mode = i & 0x3;
        let len = match mode {
            // Completely random frame with random length 0..=224
            0 => {
                let l = rng.next_usize(scratch.len() + 1);
                rng.fill_bytes(&mut scratch[..l]);
                l
            }
            // Valid frame with 1..=6 random byte mutations
            1 => {
                scratch[..AOQ_PREFIX_LEN].copy_from_slice(&base);
                let mutations = 1 + rng.next_usize(6);
                for _ in 0..mutations {
                    let pos = rng.next_usize(AOQ_PREFIX_LEN);
                    scratch[pos] = rng.next_u64() as u8;
                }
                AOQ_PREFIX_LEN
            }
            // Valid frame with targeted bit-flip in header (0..36)
            2 => {
                scratch[..AOQ_PREFIX_LEN].copy_from_slice(&base);
                let pos = rng.next_usize(36);
                let bit = 1u8 << (rng.next_usize(8) as u8);
                scratch[pos] ^= bit;
                AOQ_PREFIX_LEN
            }
            // Valid header + random crypto trailer fields (36..192)
            _ => {
                scratch[..36].copy_from_slice(&base[..36]);
                rng.fill_bytes(&mut scratch[36..AOQ_PREFIX_LEN]);
                AOQ_PREFIX_LEN
            }
        };

        let slice = &scratch[..len];
        let expected = oracle_error(slice);
        let actual = AoqPrefix::decode(slice);

        match (expected, actual) {
            (Some(exp_err), Err(got_err)) => {
                assert_eq!(got_err, exp_err, "fuzz iter {i}: wrong error variant");
                rejects += 1;
            }
            (Some(exp_err), Ok(_)) => {
                panic!("fuzz iter {i}: WRONG ACCEPT (expected {exp_err:?})");
            }
            (None, Err(got_err)) => {
                panic!("fuzz iter {i}: WRONG REJECT (got {got_err:?})");
            }
            (None, Ok(decoded)) => {
                let mut reencoded = [0u8; AOQ_PREFIX_LEN];
                decoded
                    .encode(&mut reencoded)
                    .expect("fuzz iter decoded must re-encode");
                assert_eq!(
                    &reencoded[..],
                    &slice[..AOQ_PREFIX_LEN],
                    "fuzz iter {i}: roundtrip mismatch"
                );
                accepts += 1;
            }
        }
    }

    assert!(accepts > 0 && rejects > 0);
    assert_eq!(accepts + rejects, FUZZ_ITERATIONS);
}
