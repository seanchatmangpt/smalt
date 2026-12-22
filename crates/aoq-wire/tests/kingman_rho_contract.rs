//! Kingman utilization factor contract test: `rho / (1.0 - rho)`.

fn kingman_rho_factor(rho: f64) -> f64 {
    assert!(
        (0.0..1.0).contains(&rho),
        "rho must be in [0.0, 1.0), got {rho}"
    );
    rho / (1.0 - rho)
}

#[test]
fn kingman_rho_factor_matches_expected_points() {
    let cases: [(f64, f64); 4] = [
        (0.50, 1.0),
        (0.80, 4.0),
        (0.95, 19.0),
        (0.99, 99.0),
    ];

    for (rho, expected) in cases {
        let actual = kingman_rho_factor(rho);
        assert!(
            (actual - expected).abs() < 1e-9,
            "rho={rho}: expected {expected}, got {actual}"
        );
    }
}

#[test]
#[should_panic(expected = "rho must be in [0.0, 1.0)")]
fn kingman_rho_factor_rejects_saturation() {
    let _ = kingman_rho_factor(1.0);
}

#[test]
fn kingman_rho_factor_accepts_boundary_bounds() {
    assert_eq!(kingman_rho_factor(0.0), 0.0);

    let max_rho = f64::from_bits(1.0_f64.to_bits() - 1);
    let actual = kingman_rho_factor(max_rho);
    assert!(
        actual.is_finite() && actual == 9_007_199_254_740_991.0,
        "rho={max_rho}: expected finite 9007199254740991.0, got {actual}"
    );
}

#[test]
#[should_panic(expected = "rho must be in [0.0, 1.0)")]
fn kingman_rho_factor_rejects_just_above_one() {
    let just_above = f64::from_bits(1.0_f64.to_bits() + 1);
    let _ = kingman_rho_factor(just_above);
}

#[test]
#[should_panic(expected = "rho must be in [0.0, 1.0)")]
fn kingman_rho_factor_rejects_just_below_zero() {
    let just_below = -f64::from_bits(1);
    let _ = kingman_rho_factor(just_below);
}

#[test]
#[should_panic(expected = "rho must be in [0.0, 1.0)")]
fn kingman_rho_factor_rejects_nan() {
    let _ = kingman_rho_factor(f64::NAN);
}

#[test]
#[should_panic(expected = "rho must be in [0.0, 1.0)")]
fn kingman_rho_factor_rejects_infinity() {
    let _ = kingman_rho_factor(f64::INFINITY);
}

#[test]
#[should_panic(expected = "rho must be in [0.0, 1.0)")]
fn kingman_rho_factor_rejects_neg_infinity() {
    let _ = kingman_rho_factor(f64::NEG_INFINITY);
}
