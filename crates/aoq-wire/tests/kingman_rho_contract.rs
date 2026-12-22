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
