use aoq_wire::{AoqPrefix, WireError, AOQ_PREFIX_LEN};

#[test]
fn aoq_prefix_and_slot256_alignment() {
    assert_eq!(AOQ_PREFIX_LEN, 192);
    assert_eq!(AOQ_PREFIX_LEN % 64, 0);
    assert_eq!(AOQ_PREFIX_LEN % 128, 64);
    assert_eq!(256 % 128, 0);
    assert_eq!(768 % 128, 0);
}

#[test]
fn red_witness_slot256_misaligned_offsets_rejected() {
    for offset in [1usize, 63, 64, 127, 129] {
        assert_ne!((256 + offset) % 128, 0);
        assert_ne!((768 + offset) % 128, 0);
    }

    for offset in [1usize, 63, 127, 129] {
        assert_ne!((AOQ_PREFIX_LEN + offset) % 64, 0);
        assert_eq!(
            AoqPrefix::check_alignment(256 + offset, 0),
            Err(WireError::BadAlignment)
        );
        assert_eq!(
            AoqPrefix::check_alignment(256, offset),
            Err(WireError::BadAlignment)
        );
    }

    assert_eq!(AoqPrefix::check_alignment(256, 64), Ok(5));
    assert_eq!((256 + 64) % 128, 64);
    assert_eq!((AOQ_PREFIX_LEN + 64) % 128, 0);
}
