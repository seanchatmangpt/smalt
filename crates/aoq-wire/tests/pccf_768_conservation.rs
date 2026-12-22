//! PCCFv2 768-byte conservation and alignment invariants.

#[test]
fn pccf_768_sum_and_alignment() {
    let payload: usize = 704;
    let trailer: usize = 64;
    let total: usize = payload + trailer;

    assert_eq!(total, 768);
    assert_eq!(total % 64, 0);
    assert_eq!(total % 128, 0);
}

#[test]
fn frame_4800_alignment() {
    let frame: usize = 4800;

    assert_eq!(frame % 64, 0);
    assert_eq!(frame % 128, 64);
}

const ERR_PCCFV2_768B_CONSERVATION_MISMATCH: u16 = 0xE607;

fn check_pccf_768_envelope(
    env: &[u8; 768],
    payload_len: usize,
    expected_trailer: &[u8; 64],
) -> Result<(), u16> {
    if payload_len.checked_add(expected_trailer.len()) != Some(env.len()) {
        return Err(ERR_PCCFV2_768B_CONSERVATION_MISMATCH);
    }
    if env[payload_len..768] != *expected_trailer {
        return Err(ERR_PCCFV2_768B_CONSERVATION_MISMATCH);
    }
    Ok(())
}

#[test]
fn red_witness_trailing_boundary_bitflip_fails_closed() {
    let payload_len: usize = 704;
    let trailer: [u8; 64] = [0xA5; 64];
    let mut env = [0u8; 768];
    env[payload_len..768].copy_from_slice(&trailer);

    // Positive baseline: intact 768-byte envelope passes conservation and alignment.
    assert_eq!(aoq_wire::AoqPrefix::check_alignment(payload_len, 64), Ok(12));
    assert_eq!(check_pccf_768_envelope(&env, payload_len, &trailer), Ok(()));

    // Red witness 1: single-bit flip at trailer start boundary (byte 704) fails closed with 0xE607.
    let mut tampered_start = env;
    tampered_start[payload_len] ^= 0x01;
    assert_eq!(
        check_pccf_768_envelope(&tampered_start, payload_len, &trailer),
        Err(ERR_PCCFV2_768B_CONSERVATION_MISMATCH)
    );

    // Red witness 2: single-bit flip at final trailing byte (byte 767) fails closed with 0xE607.
    let mut tampered_end = env;
    tampered_end[767] ^= 0x01;
    assert_eq!(
        check_pccf_768_envelope(&tampered_end, payload_len, &trailer),
        Err(ERR_PCCFV2_768B_CONSERVATION_MISMATCH)
    );

    // Red witness 3: 1-byte trailer truncation/conservation drift fails closed in both checks.
    assert_eq!(
        aoq_wire::AoqPrefix::check_alignment(payload_len, 63),
        Err(aoq_wire::WireError::BadAlignment)
    );
    assert_eq!(
        check_pccf_768_envelope(&env, payload_len - 1, &trailer),
        Err(ERR_PCCFV2_768B_CONSERVATION_MISMATCH)
    );
}
