#![forbid(unsafe_code)]

//! Wire amplification contract test for `AoQ v26.12.21` 192-byte (`0xC0`) framing.
//!
//! Asserts exact 64-byte morsel padding, morsel counts, and total wire bytes
//! (`AOQ_PREFIX_LEN + payload + pad`) for `256`, `1350`, `4080`, `16384`, and `65536` B payloads.

use aoq_wire::{AoqPrefix, WireError, AOQ_PREFIX_LEN};

#[test]
fn wire_amplification_contract_exact_pad_morsels_and_total() {
    assert_eq!(AOQ_PREFIX_LEN, 192);

    // (payload_bytes, expected_pad, expected_morsels, expected_total)
    let cases: [(usize, usize, usize, usize); 5] = [
        (256, 0, 4, 448),
        (1_350, 58, 22, 1_600),
        (4_080, 16, 64, 4_288),
        (16_384, 0, 256, 16_576),
        (65_536, 0, 1_024, 65_728),
    ];

    for (payload, expected_pad, expected_morsels, expected_total) in cases {
        let pad = (64 - (payload % 64)) % 64;
        assert_eq!(pad, expected_pad, "payload={payload}: unexpected pad");

        let morsels = AoqPrefix::check_alignment(payload, pad)
            .expect("payload + minimal 64B pad must align cleanly");
        assert_eq!(
            morsels, expected_morsels,
            "payload={payload}: unexpected morsel count"
        );

        let total = AOQ_PREFIX_LEN + payload + pad;
        assert_eq!(
            total, expected_total,
            "payload={payload}: unexpected total wire bytes"
        );
        assert_eq!(total % 64, 0, "payload={payload}: total must be 64B aligned");

        // Red witness: off-by-one padding must be rejected with BadAlignment.
        assert_eq!(
            AoqPrefix::check_alignment(payload, pad + 1),
            Err(WireError::BadAlignment),
            "payload={payload}: unaligned pad must fail closed"
        );
    }
}
