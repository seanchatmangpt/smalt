#![no_std]
#![forbid(unsafe_code)]

//! Canonical `AoQ v26.12.21` 192-byte (`0xC0`) wire prefix.
//!
//! Layout (big-endian, fixed 192 B = 3 × 64 B cachelines, zero legacy `fnv1a32`):
//! - `0x00..0x04` `magic`         `[u8; 4]`  = `b"AOQ\0"`
//! - `0x04..0x08` `calver`        `u32` BE   = `0x2612_2100` (BCD 26.12.21.00)
//! - `0x08..0x10` `lease_epoch`   `u64` BE
//! - `0x10..0x18` `frame_seq`     `u64` BE
//! - `0x18..0x1A` `profile_id`    `u16` BE   = `0x0014` (`cnsa2-nss`) | `0x0015` (`eu-nato-hybrid`)
//! - `0x1A..0x1C` `flags`         `u16` BE   = known mask `0x000F`
//! - `0x1C..0x20` `payload_len`   `u32` BE   = `0..=65_536`
//! - `0x20..0x24` `gleif_elf`     `[u8; 4]`  = ISO 20275 `[A-Z0-9]{4}`
//! - `0x24..0x30` `aead_iv`       `[u8; 12]`
//! - `0x30..0x40` `prefix_tag`    `[u8; 16]` (AES-256-GMAC tag over 176 B AAD)
//! - `0x40..0x80` `slab_sha512`   `[u8; 64]` (FIPS 180-4 SHA-512)
//! - `0x80..0xA0` `lease_nonce`   `[u8; 32]`
//! - `0xA0..0xC0` `label_binding` `[u8; 32]`

use core::hint::black_box;

pub const AOQ_MAGIC: [u8; 4] = *b"AOQ\0";
pub const AOQ_CALVER_BCD: u32 = 0x2612_2100;
pub const AOQ_PREFIX_LEN: usize = 192;
pub const AOQ_AAD_LEN: usize = 176;
pub const AOQ_MAX_PAYLOAD: usize = 65_536;

pub const PROFILE_CNSA2_NSS: u16 = 0x0014;
pub const PROFILE_EU_NATO_HYBRID: u16 = 0x0015;
pub const FLAG_KNOWN_MASK: u16 = 0x000F;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WireError {
    Truncated,
    BadMagic,
    BadCalver,
    BadProfile,
    UnknownFlags,
    BadGleifElf,
    PayloadTooLarge,
    BadAlignment,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AoqPrefix {
    pub profile_id: u16,
    pub flags: u16,
    pub gleif_elf: [u8; 4],
    pub payload_len: u32,
    pub lease_epoch: u64,
    pub frame_seq: u64,
    pub aead_iv: [u8; 12],
    pub prefix_tag: [u8; 16],
    pub slab_sha512: [u8; 64],
    pub lease_nonce: [u8; 32],
    pub label_binding: [u8; 32],
}

impl AoqPrefix {
    /// Pre-allocation bounds check & decode. Zero heap allocations, zero panics.
    pub fn decode(bytes: &[u8]) -> Result<Self, WireError> {
        if bytes.len() < AOQ_PREFIX_LEN {
            return Err(WireError::Truncated);
        }
        if bytes[0..4] != AOQ_MAGIC {
            return Err(WireError::BadMagic);
        }
        let calver = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
        if calver != AOQ_CALVER_BCD {
            return Err(WireError::BadCalver);
        }
        let lease_epoch = u64::from_be_bytes([
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15],
        ]);
        let frame_seq = u64::from_be_bytes([
            bytes[16], bytes[17], bytes[18], bytes[19], bytes[20], bytes[21], bytes[22], bytes[23],
        ]);
        let profile_id = u16::from_be_bytes([bytes[24], bytes[25]]);
        if profile_id != PROFILE_CNSA2_NSS && profile_id != PROFILE_EU_NATO_HYBRID {
            return Err(WireError::BadProfile);
        }
        let flags = u16::from_be_bytes([bytes[26], bytes[27]]);
        if flags & !FLAG_KNOWN_MASK != 0 {
            return Err(WireError::UnknownFlags);
        }
        let payload_len = u32::from_be_bytes([bytes[28], bytes[29], bytes[30], bytes[31]]);
        if (payload_len as usize) > AOQ_MAX_PAYLOAD {
            return Err(WireError::PayloadTooLarge);
        }
        let gleif_elf = [bytes[32], bytes[33], bytes[34], bytes[35]];
        if !gleif_elf
            .iter()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
        {
            return Err(WireError::BadGleifElf);
        }

        let mut aead_iv = [0u8; 12];
        aead_iv.copy_from_slice(&bytes[36..48]);
        let mut prefix_tag = [0u8; 16];
        prefix_tag.copy_from_slice(&bytes[48..64]);
        let mut slab_sha512 = [0u8; 64];
        slab_sha512.copy_from_slice(&bytes[64..128]);
        let mut lease_nonce = [0u8; 32];
        lease_nonce.copy_from_slice(&bytes[128..160]);
        let mut label_binding = [0u8; 32];
        label_binding.copy_from_slice(&bytes[160..192]);

        Ok(Self {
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
        })
    }

    /// Encode into a caller-supplied 192 B buffer. Zero heap allocations.
    pub fn encode(&self, out: &mut [u8; AOQ_PREFIX_LEN]) -> Result<(), WireError> {
        if self.profile_id != PROFILE_CNSA2_NSS && self.profile_id != PROFILE_EU_NATO_HYBRID {
            return Err(WireError::BadProfile);
        }
        if self.flags & !FLAG_KNOWN_MASK != 0 {
            return Err(WireError::UnknownFlags);
        }
        if !self
            .gleif_elf
            .iter()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit())
        {
            return Err(WireError::BadGleifElf);
        }
        if (self.payload_len as usize) > AOQ_MAX_PAYLOAD {
            return Err(WireError::PayloadTooLarge);
        }

        out[0..4].copy_from_slice(&AOQ_MAGIC);
        out[4..8].copy_from_slice(&AOQ_CALVER_BCD.to_be_bytes());
        out[8..16].copy_from_slice(&self.lease_epoch.to_be_bytes());
        out[16..24].copy_from_slice(&self.frame_seq.to_be_bytes());
        out[24..26].copy_from_slice(&self.profile_id.to_be_bytes());
        out[26..28].copy_from_slice(&self.flags.to_be_bytes());
        out[28..32].copy_from_slice(&self.payload_len.to_be_bytes());
        out[32..36].copy_from_slice(&self.gleif_elf);
        out[36..48].copy_from_slice(&self.aead_iv);
        out[48..64].copy_from_slice(&self.prefix_tag);
        out[64..128].copy_from_slice(&self.slab_sha512);
        out[128..160].copy_from_slice(&self.lease_nonce);
        out[160..192].copy_from_slice(&self.label_binding);
        Ok(())
    }

    /// Check `payload_len + pad_len == morsel_count * 64`.
    pub fn check_alignment(payload_len: usize, pad_len: usize) -> Result<usize, WireError> {
        let total = payload_len
            .checked_add(pad_len)
            .ok_or(WireError::BadAlignment)?;
        if total % 64 != 0 || payload_len > AOQ_MAX_PAYLOAD {
            return Err(WireError::BadAlignment);
        }
        Ok(total / 64)
    }
}

/// Branchless, constant-time fixed-size header validator.
///
/// Returns `0` when all header fields are valid and `0xE812` on any invalid
/// `magic`, `calver`, `profile_id`, `flags`, `payload_len`, or `gleif_elf`.
#[inline(never)]
pub fn validate_header_ct(bytes: &[u8; AOQ_PREFIX_LEN]) -> u32 {
    let magic_diff = (black_box(bytes[0] ^ AOQ_MAGIC[0]) as u32)
        | (black_box(bytes[1] ^ AOQ_MAGIC[1]) as u32)
        | (black_box(bytes[2] ^ AOQ_MAGIC[2]) as u32)
        | (black_box(bytes[3] ^ AOQ_MAGIC[3]) as u32);
    let bad_magic = (magic_diff | magic_diff.wrapping_neg()) >> 31;

    let calver = u32::from_be_bytes([
        black_box(bytes[4]),
        black_box(bytes[5]),
        black_box(bytes[6]),
        black_box(bytes[7]),
    ]);
    let calver_diff = calver ^ AOQ_CALVER_BCD;
    let bad_calver = (calver_diff | calver_diff.wrapping_neg()) >> 31;

    let profile_id = u16::from_be_bytes([black_box(bytes[24]), black_box(bytes[25])]) as u32;
    let p0_diff = profile_id ^ (PROFILE_CNSA2_NSS as u32);
    let p1_diff = profile_id ^ (PROFILE_EU_NATO_HYBRID as u32);
    let bad_p0 = (p0_diff | p0_diff.wrapping_neg()) >> 31;
    let bad_p1 = (p1_diff | p1_diff.wrapping_neg()) >> 31;
    let bad_profile = bad_p0 & bad_p1;

    let flags = u16::from_be_bytes([black_box(bytes[26]), black_box(bytes[27])]) as u32;
    let flags_diff = flags & (!(FLAG_KNOWN_MASK as u32) & 0xFFFF);
    let bad_flags = (flags_diff | flags_diff.wrapping_neg()) >> 31;

    let payload_len = u32::from_be_bytes([
        black_box(bytes[28]),
        black_box(bytes[29]),
        black_box(bytes[30]),
        black_box(bytes[31]),
    ]);
    let bad_payload = ((AOQ_MAX_PAYLOAD as u64).wrapping_sub(payload_len as u64) >> 63) as u32;

    let elf_b0 = black_box(bytes[32]) as u32;
    let elf_b1 = black_box(bytes[33]) as u32;
    let elf_b2 = black_box(bytes[34]) as u32;
    let elf_b3 = black_box(bytes[35]) as u32;

    let bad_elf_b0 = (((!(elf_b0.wrapping_sub(b'A' as u32) >> 31))
        & (!((b'Z' as u32).wrapping_sub(elf_b0) >> 31)))
        | ((!(elf_b0.wrapping_sub(b'0' as u32) >> 31))
            & (!((b'9' as u32).wrapping_sub(elf_b0) >> 31))))
        & 1
        ^ 1;
    let bad_elf_b1 = (((!(elf_b1.wrapping_sub(b'A' as u32) >> 31))
        & (!((b'Z' as u32).wrapping_sub(elf_b1) >> 31)))
        | ((!(elf_b1.wrapping_sub(b'0' as u32) >> 31))
            & (!((b'9' as u32).wrapping_sub(elf_b1) >> 31))))
        & 1
        ^ 1;
    let bad_elf_b2 = (((!(elf_b2.wrapping_sub(b'A' as u32) >> 31))
        & (!((b'Z' as u32).wrapping_sub(elf_b2) >> 31)))
        | ((!(elf_b2.wrapping_sub(b'0' as u32) >> 31))
            & (!((b'9' as u32).wrapping_sub(elf_b2) >> 31))))
        & 1
        ^ 1;
    let bad_elf_b3 = (((!(elf_b3.wrapping_sub(b'A' as u32) >> 31))
        & (!((b'Z' as u32).wrapping_sub(elf_b3) >> 31)))
        | ((!(elf_b3.wrapping_sub(b'0' as u32) >> 31))
            & (!((b'9' as u32).wrapping_sub(elf_b3) >> 31))))
        & 1
        ^ 1;
    let bad_elf = bad_elf_b0 | bad_elf_b1 | bad_elf_b2 | bad_elf_b3;

    let bad = black_box(bad_magic | bad_calver | bad_profile | bad_flags | bad_payload | bad_elf);
    let mask = bad.wrapping_neg();
    black_box(mask & 0xE812)
}

/// Branchless, constant-time profile identifier predicate.
///
/// Returns `0xFFFF_FFFF_FFFF_FFFF` iff `profile_id` is `PROFILE_CNSA2_NSS`
/// or `PROFILE_EU_NATO_HYBRID`, else `0`.
#[inline(never)]
pub fn ct_profile_ok(profile_id: u16) -> u64 {
    let p = black_box(profile_id as u64);
    let d0 = black_box(p ^ (PROFILE_CNSA2_NSS as u64));
    let d1 = black_box(p ^ (PROFILE_EU_NATO_HYBRID as u64));
    let nz0 = (d0 | d0.wrapping_neg()) >> 63;
    let nz1 = (d1 | d1.wrapping_neg()) >> 63;
    let bad = black_box(nz0 & nz1);
    let ok = black_box(bad ^ 1);
    black_box(ok.wrapping_neg())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> AoqPrefix {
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
    fn roundtrip_and_tamper_refusal() {
        let p = sample();
        let mut buf = [0u8; AOQ_PREFIX_LEN];
        p.encode(&mut buf).unwrap();
        assert_eq!(AoqPrefix::decode(&buf).unwrap(), p);

        // Red witnesses: bad magic, bad calver, bad profile, unknown flags, oversize payload
        let mut bad = buf;
        bad[0] = b'1';
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadMagic));

        let mut bad = buf;
        bad[4] = 0x25;
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadCalver));

        let mut bad = buf;
        bad[25] = 0x99;
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::BadProfile));

        let mut bad = buf;
        bad[26] = 0xFF;
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::UnknownFlags));

        let mut bad = buf;
        bad[28..32].copy_from_slice(&(65_537u32).to_be_bytes());
        assert_eq!(AoqPrefix::decode(&bad), Err(WireError::PayloadTooLarge));
    }

    #[test]
    fn validate_header_ct_accepts_valid_and_rejects_tamper() {
        let mut buf = [0u8; AOQ_PREFIX_LEN];
        sample().encode(&mut buf).unwrap();
        assert_eq!(validate_header_ct(&buf), 0);

        let mut p_eu = sample();
        p_eu.profile_id = PROFILE_EU_NATO_HYBRID;
        p_eu.flags = FLAG_KNOWN_MASK;
        p_eu.gleif_elf = *b"0Z9A";
        p_eu.payload_len = AOQ_MAX_PAYLOAD as u32;
        p_eu.encode(&mut buf).unwrap();
        assert_eq!(validate_header_ct(&buf), 0);

        let mut bad = buf;
        bad[0] = b'X';
        assert_eq!(validate_header_ct(&bad), 0xE812);

        let mut bad = buf;
        bad[7] = 0x01;
        assert_eq!(validate_header_ct(&bad), 0xE812);

        let mut bad = buf;
        bad[25] = 0x16;
        assert_eq!(validate_header_ct(&bad), 0xE812);

        let mut bad = buf;
        bad[27] = 0x10;
        assert_eq!(validate_header_ct(&bad), 0xE812);

        let mut bad = buf;
        bad[28..32].copy_from_slice(&(65_537u32).to_be_bytes());
        assert_eq!(validate_header_ct(&bad), 0xE812);

        let mut bad = buf;
        bad[28..32].copy_from_slice(&u32::MAX.to_be_bytes());
        assert_eq!(validate_header_ct(&bad), 0xE812);

        let mut bad = buf;
        bad[32] = b'a';
        assert_eq!(validate_header_ct(&bad), 0xE812);

        let mut bad = buf;
        bad[35] = b'-';
        assert_eq!(validate_header_ct(&bad), 0xE812);
    }

    #[test]
    fn ct_profile_ok_accepts_allowed_and_rejects_others() {
        assert_eq!(ct_profile_ok(PROFILE_CNSA2_NSS), 0xFFFF_FFFF_FFFF_FFFF);
        assert_eq!(ct_profile_ok(PROFILE_EU_NATO_HYBRID), 0xFFFF_FFFF_FFFF_FFFF);
        assert_eq!(ct_profile_ok(0x0000), 0);
        assert_eq!(ct_profile_ok(0x0013), 0);
        assert_eq!(ct_profile_ok(0x0016), 0);
        assert_eq!(ct_profile_ok(u16::MAX), 0);
    }
}
