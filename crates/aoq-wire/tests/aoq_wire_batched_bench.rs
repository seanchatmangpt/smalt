//! Batched-loop (`K = 1_000`) latency benchmark for `aoq-wire`.
//!
//! Timing `K = 1_000` operations per `Instant` bracket eliminates the `41.67 ns`
//! (`1 / 24 MHz`) Apple Silicon hardware timer quantization floor seen in
//! single-operation measurements.
//!
//! Zero external dependencies, zero heap allocations in the hot loop, zero sleeps.

use aoq_wire::{AoqPrefix, WireError, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS};
use std::hint::black_box;
use std::time::Instant;

const BATCH_K: usize = 1_000;
const WARMUP_BATCHES: usize = 20;
const SAMPLE_BATCHES: usize = 200;

fn sample_prefix() -> AoqPrefix {
    AoqPrefix {
        profile_id: PROFILE_CNSA2_NSS,
        flags: 0x0001,
        gleif_elf: *b"ABCD",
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

struct Stats {
    min_ns_per_op: f64,
    p50_ns_per_op: f64,
    p95_ns_per_op: f64,
    p99_ns_per_op: f64,
    mean_ns_per_op: f64,
}

fn summarize(samples: &mut [f64]) -> Stats {
    samples.sort_by(|a, b| a.total_cmp(b));
    let n = samples.len();
    let pct = |p: usize| -> f64 {
        let idx = ((n - 1) * p) / 100;
        samples[idx]
    };
    let mean = samples.iter().sum::<f64>() / (n as f64);
    Stats {
        min_ns_per_op: samples[0],
        p50_ns_per_op: pct(50),
        p95_ns_per_op: pct(95),
        p99_ns_per_op: pct(99),
        mean_ns_per_op: mean,
    }
}

#[test]
fn aoq_wire_batched_k1000_bench() {
    let prefix = sample_prefix();
    let mut encoded = [0u8; AOQ_PREFIX_LEN];
    prefix.encode(&mut encoded).expect("valid prefix encodes");
    assert_eq!(AoqPrefix::decode(&encoded).expect("valid prefix decodes"), prefix);

    // Pre-build a tampered buffer for `validation_refusal` (red witness: bad profile).
    let mut bad_buf = encoded;
    bad_buf[24] = 0x99;
    bad_buf[25] = 0x99;
    assert_eq!(AoqPrefix::decode(&bad_buf), Err(WireError::BadProfile));

    // --- 1. encode ---
    let mut enc_samples = [0.0f64; SAMPLE_BATCHES];
    let mut out = [0u8; AOQ_PREFIX_LEN];
    for _ in 0..WARMUP_BATCHES {
        for _ in 0..BATCH_K {
            let p = black_box(&prefix);
            let res = p.encode(black_box(&mut out));
            debug_assert!(res.is_ok());
            black_box(&out);
        }
    }
    for slot in &mut enc_samples {
        let start = Instant::now();
        for _ in 0..BATCH_K {
            let p = black_box(&prefix);
            let res = p.encode(black_box(&mut out));
            black_box(res.is_ok());
            black_box(&out);
        }
        let elapsed_ns = start.elapsed().as_nanos() as f64;
        *slot = elapsed_ns / (BATCH_K as f64);
    }
    let enc = summarize(&mut enc_samples);

    // --- 2. decode ---
    let mut dec_samples = [0.0f64; SAMPLE_BATCHES];
    for _ in 0..WARMUP_BATCHES {
        for _ in 0..BATCH_K {
            let res = AoqPrefix::decode(black_box(&encoded));
            debug_assert!(res.is_ok());
            black_box(&res);
        }
    }
    for slot in &mut dec_samples {
        let start = Instant::now();
        for _ in 0..BATCH_K {
            let res = AoqPrefix::decode(black_box(&encoded));
            black_box(&res);
        }
        let elapsed_ns = start.elapsed().as_nanos() as f64;
        *slot = elapsed_ns / (BATCH_K as f64);
    }
    let dec = summarize(&mut dec_samples);

    // --- 3. validation_refusal ---
    let mut ref_samples = [0.0f64; SAMPLE_BATCHES];
    for _ in 0..WARMUP_BATCHES {
        for _ in 0..BATCH_K {
            let res = AoqPrefix::decode(black_box(&bad_buf));
            debug_assert_eq!(res, Err(WireError::BadProfile));
            black_box(&res);
        }
    }
    for slot in &mut ref_samples {
        let start = Instant::now();
        for _ in 0..BATCH_K {
            let res = AoqPrefix::decode(black_box(&bad_buf));
            black_box(&res);
        }
        let elapsed_ns = start.elapsed().as_nanos() as f64;
        *slot = elapsed_ns / (BATCH_K as f64);
    }
    let ref_stats = summarize(&mut ref_samples);

    // Emit single JSON line for machine parsing.
    println!(
        "{{\"bench\":\"aoq_wire_batched_k1000\",\"batch_k\":{k},\"sample_batches\":{s},\"warmup_batches\":{w},\"encode_ns_per_op\":{{\"min\":{em:.3},\"p50\":{e50:.3},\"p95\":{e95:.3},\"p99\":{e99:.3},\"mean\":{ea:.3}}},\"decode_ns_per_op\":{{\"min\":{dm:.3},\"p50\":{d50:.3},\"p95\":{d95:.3},\"p99\":{d99:.3},\"mean\":{da:.3}}},\"validation_refusal_ns_per_op\":{{\"min\":{rm:.3},\"p50\":{r50:.3},\"p95\":{r95:.3},\"p99\":{r99:.3},\"mean\":{ra:.3}}}}}",
        k = BATCH_K,
        s = SAMPLE_BATCHES,
        w = WARMUP_BATCHES,
        em = enc.min_ns_per_op,
        e50 = enc.p50_ns_per_op,
        e95 = enc.p95_ns_per_op,
        e99 = enc.p99_ns_per_op,
        ea = enc.mean_ns_per_op,
        dm = dec.min_ns_per_op,
        d50 = dec.p50_ns_per_op,
        d95 = dec.p95_ns_per_op,
        d99 = dec.p99_ns_per_op,
        da = dec.mean_ns_per_op,
        rm = ref_stats.min_ns_per_op,
        r50 = ref_stats.p50_ns_per_op,
        r95 = ref_stats.p95_ns_per_op,
        r99 = ref_stats.p99_ns_per_op,
        ra = ref_stats.mean_ns_per_op,
    );

    for s in [&enc, &dec, &ref_stats] {
        assert!(s.p50_ns_per_op >= 0.0);
        assert!(s.p50_ns_per_op <= s.p95_ns_per_op && s.p95_ns_per_op <= s.p99_ns_per_op);
    }
}
