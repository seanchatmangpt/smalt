use aoq_wire::{AoqPrefix, WireError, AOQ_PREFIX_LEN, PROFILE_CNSA2_NSS};
use std::alloc::{GlobalAlloc, Layout, System};
use std::hint::black_box;
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Instant;

struct TrackingAlloc;

static ALLOC_CALLS: AtomicUsize = AtomicUsize::new(0);
static ALLOC_BYTES: AtomicUsize = AtomicUsize::new(0);

#[global_allocator]
static GLOBAL: TrackingAlloc = TrackingAlloc;

unsafe impl GlobalAlloc for TrackingAlloc {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        ALLOC_CALLS.fetch_add(1, Ordering::Relaxed);
        ALLOC_BYTES.fetch_add(layout.size(), Ordering::Relaxed);
        unsafe { System.alloc(layout) }
    }

    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        unsafe { System.dealloc(ptr, layout) }
    }
}

fn reset_alloc_counters() {
    ALLOC_CALLS.store(0, Ordering::SeqCst);
    ALLOC_BYTES.store(0, Ordering::SeqCst);
}

fn read_alloc_counters() -> (usize, usize) {
    (
        ALLOC_CALLS.load(Ordering::SeqCst),
        ALLOC_BYTES.load(Ordering::SeqCst),
    )
}

fn canonical_sample() -> AoqPrefix {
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

fn percentile_ns(sorted: &[u64], num: usize, den: usize) -> u64 {
    let idx = (sorted.len() * num) / den;
    sorted[idx.min(sorted.len() - 1)]
}

fn bench_op<F>(n: usize, warmup: usize, mut f: F) -> (usize, usize, u64, u64, u64, u64)
where
    F: FnMut(),
{
    for _ in 0..warmup {
        f();
    }
    let mut samples = Vec::with_capacity(n);
    reset_alloc_counters();
    for _ in 0..n {
        let t0 = Instant::now();
        f();
        let dt = t0.elapsed().as_nanos() as u64;
        samples.push(dt);
    }
    let (allocs, bytes) = read_alloc_counters();
    samples.sort_unstable();
    let p50 = percentile_ns(&samples, 50, 100);
    let p95 = percentile_ns(&samples, 95, 100);
    let p99 = percentile_ns(&samples, 99, 100);
    let p999 = percentile_ns(&samples, 999, 1000);
    (allocs, bytes, p50, p95, p99, p999)
}

fn git_sha() -> String {
    Command::new("git")
        .args(["rev-parse", "HEAD"])
        .output()
        .ok()
        .and_then(|o| {
            if o.status.success() {
                String::from_utf8(o.stdout)
                    .ok()
                    .map(|s| s.trim().to_string())
            } else {
                None
            }
        })
        .unwrap_or_else(|| "unknown".to_string())
}

fn cpu_os_fingerprint() -> String {
    let uname = Command::new("uname")
        .args(["-smr"])
        .output()
        .ok()
        .and_then(|o| {
            if o.status.success() {
                String::from_utf8(o.stdout)
                    .ok()
                    .map(|s| s.trim().to_string())
            } else {
                None
            }
        })
        .unwrap_or_else(|| format!("{}-{}", std::env::consts::OS, std::env::consts::ARCH));
    format!("{}/{} ({})", std::env::consts::OS, std::env::consts::ARCH, uname)
}

#[test]
fn aoq_wire_zero_alloc_bench() {
    let n: usize = 10_000;
    let warmup: usize = 1_000;

    let sample = canonical_sample();
    let mut enc_buf = [0u8; AOQ_PREFIX_LEN];

    let (enc_allocs, enc_bytes, enc_p50, enc_p95, enc_p99, enc_p999) =
        bench_op(n, warmup, || {
            let res = black_box(&sample).encode(black_box(&mut enc_buf));
            let _ = black_box(res);
        });
    assert_eq!(enc_allocs, 0, "encode must perform 0 heap allocations");
    assert_eq!(enc_bytes, 0, "encode must allocate 0 bytes");
    assert!(enc_p50 <= enc_p95 && enc_p95 <= enc_p99 && enc_p99 <= enc_p999);

    let dec_buf = enc_buf;
    let (dec_allocs, dec_bytes, dec_p50, dec_p95, dec_p99, dec_p999) =
        bench_op(n, warmup, || {
            let res = AoqPrefix::decode(black_box(&dec_buf));
            let _ = black_box(res);
        });
    assert_eq!(dec_allocs, 0, "decode must perform 0 heap allocations");
    assert_eq!(dec_bytes, 0, "decode must allocate 0 bytes");
    assert!(dec_p50 <= dec_p95 && dec_p95 <= dec_p99 && dec_p99 <= dec_p999);

    let mut bad_buf = enc_buf;
    bad_buf[0] ^= 0x01;
    assert_eq!(AoqPrefix::decode(&bad_buf), Err(WireError::BadMagic));
    let (ref_allocs, ref_bytes, ref_p50, ref_p95, ref_p99, ref_p999) =
        bench_op(n, warmup, || {
            let res = AoqPrefix::decode(black_box(&bad_buf));
            let _ = black_box(res);
        });
    assert_eq!(
        ref_allocs, 0,
        "validation_refusal must perform 0 heap allocations"
    );
    assert_eq!(ref_bytes, 0, "validation_refusal must allocate 0 bytes");
    assert!(ref_p50 <= ref_p95 && ref_p95 <= ref_p99 && ref_p99 <= ref_p999);

    let sha = git_sha();
    let fp = cpu_os_fingerprint();

    println!(
        "{{\"git_sha\":\"{sha}\",\"cpu_os\":\"{fp}\",\"N\":{n},\
\"encode\":{{\"allocs\":{enc_allocs},\"bytes\":{enc_bytes},\"p50\":{enc_p50},\"p95\":{enc_p95},\"p99\":{enc_p99},\"p99.9\":{enc_p999}}},\
\"decode\":{{\"allocs\":{dec_allocs},\"bytes\":{dec_bytes},\"p50\":{dec_p50},\"p95\":{dec_p95},\"p99\":{dec_p99},\"p99.9\":{dec_p999}}},\
\"validation_refusal\":{{\"allocs\":{ref_allocs},\"bytes\":{ref_bytes},\"p50\":{ref_p50},\"p95\":{ref_p95},\"p99\":{ref_p99},\"p99.9\":{ref_p999}}}}}"
    );
}
