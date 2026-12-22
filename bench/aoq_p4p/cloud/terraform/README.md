# AoQ P4P Cloud Terraform (`us-east-1`)

Infrastructure baseline for the 3-AZ AoQ P4P cloud benchmark harness.

## On-Demand Compute Rates (`us-east-1`)

| Topology | On-Demand Compute Rate | Notes |
| --- | ---: | --- |
| 4-node | `$2.99/hr` | Compute-only `us-east-1` On-Demand baseline |
| 6-node | `$4.27/hr` | Compute-only `us-east-1` On-Demand baseline |

## `EXCLUSIONS`

The compute rates above **exclude**:

- Cross-AZ network egress charges
- EBS volume and provisioned IOPS charges
- Physical FIPS 140-3 HSM provisioning and lease costs
- `BIS CCATS` export-classification and compliance costs

## Byte-for-Byte Pre-Flight Gate

Before provisioning infrastructure or recording cloud benchmark results:

1. Verify `smalt` artifacts pass the byte-for-byte pre-flight gate (full 128-hex lowercase `sha512:` ABI v2 digests only).
2. Confirm configuration files in this directory match the expected provider constraints in [`versions.tf`](./versions.tf) under a single foreground builder (`build_ceiling = 1`).
3. Keep standing labels honest (`ga_eligible = false`) until real 3-AZ Linux `netem`, physical FIPS 140-3 HSM, `BIS CCATS`, and `11n` evidence exist.

## Standing Constraints

- No live cloud runs, `terraform` commands, or unauthenticated loopback benchmarks are substituted for 3-AZ evidence.
- Use `shasum -a 512` only for artifact digests.
