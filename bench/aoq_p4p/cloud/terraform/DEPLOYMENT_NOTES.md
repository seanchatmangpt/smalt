# Deployment Notes — AoQ P4P 3-AZ Cloud Terraform

Operational notes for deploying and verifying the 3-AZ `us-east-1` AoQ P4P benchmark topology in this directory.

## 1. `enable_public_egress` Toggle

Controlled by `var.enable_public_egress` in [variables.tf](./variables.tf) (type `bool`, default `true`) and wired into networking resources in [main.tf](./main.tf):

- **When `true` (default):**
  - Creates `aws_internet_gateway.bench` (`count = 1`).
  - Sets `map_public_ip_on_launch = true` on all 3 `aws_subnet.bench` subnets.
  - Creates `aws_route_table.bench` (`count = 1`) with a default `0.0.0.0/0` route pointing to the Internet Gateway and associates it with all 3 subnets via `aws_route_table_association.bench`.
  - Allows outbound connectivity on boot for package installation (`dnf`/system packages) and AWS SSM Session Manager endpoints without requiring a NAT Gateway or VPC endpoints.
- **When `false`:**
  - Omits the Internet Gateway, default route table, and route table associations (`count = 0`).
  - Sets `map_public_ip_on_launch = false` on all subnets.
  - Operators must provide private egress (e.g., NAT Gateway or VPC endpoints for SSM) if package installation or SSM sessions are required.

Toggling `enable_public_egress` never opens public ingress; all ingress rules remain restricted to `var.vpc_cidr`.

## 2. SSM-Only Access

Instances have no SSH key pair, no bastion host, and no TCP port `22` ingress rule:

- `aws_iam_role.ssm` allows `ec2.amazonaws.com` to assume the role (`sts:AssumeRole`).
- `aws_iam_role_policy_attachment.ssm_core` attaches `arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore`.
- `aws_iam_instance_profile.ssm` is attached to all `aws_instance.server` (3x `c8gd.4xlarge`) and `aws_instance.client` (default 3x `c8g.4xlarge`, configurable `1..3`) nodes.
- Instance metadata enforces IMDSv2 (`http_tokens = "required"`, `http_put_response_hop_limit = 1`), and root `gp3` volumes are encrypted (`encrypted = true`, `delete_on_termination = true`).

Connect to nodes via AWS Systems Manager Session Manager using the instance IDs exported by `server_instance_ids` and `client_instance_ids`.

## 3. No Public Ingress on `4433` / `9092` / `9093`

`aws_security_group.bench` restricts **all** ingress rules strictly to `var.vpc_cidr` (`10.42.0.0/16` by default):

| Port | Protocol | CIDR | Purpose |
| ---: | --- | --- | --- |
| `4433` | `udp` | `var.vpc_cidr` | AoQ QUIC/UDP transport |
| `4433` | `tcp` | `var.vpc_cidr` | AoQ TLS/TCP transport |
| `9092` | `tcp` | `var.vpc_cidr` | Broker client port |
| `9093` | `tcp` | `var.vpc_cidr` | Broker controller/Raft port |
| `-1` | `icmp` | `var.vpc_cidr` | RTT and MTU verification |

There is **no** `0.0.0.0/0` ingress rule on `4433`, `9092`, `9093`, or any other port. Outbound egress allows `0.0.0.0/0` (`protocol = "-1"`) for SSM and package installation.

## 4. `verify_tf_parity.sh` Pre-Apply Gate

Run [verify_tf_parity.sh](./verify_tf_parity.sh) in the foreground before any `terraform apply` (under `build_ceiling = 1`):

```bash
./bench/aoq_p4p/cloud/terraform/verify_tf_parity.sh
```

The script fails closed (`set -euo pipefail`) if any of the following checks fail:

1. **Golden vector SHA-512 parity:** Verifies `shasum -a 512` of `test/data/aoq_v3_golden.hex` and `test/data/aoq_26_12_21_golden.hex` against their pinned 128-hex lowercase digests.
2. **Terraform binary presence:** Confirms `terraform` is available in `PATH`.
3. **Formatting:** Runs `terraform fmt -check -recursive` on this directory.
4. **Validation:** Runs `terraform -chdir=... validate`.
5. **Manifest checksums:** Verifies `TF_SHA512SUMS.txt` using `shasum -a 512 -c` (note: `TF_SHA512SUMS.txt` must be present and up to date before running the gate).

Keep standing labels honest (`ga_eligible = false`) until real 3-AZ Linux `netem`, physical FIPS 140-3 HSM, `BIS CCATS`, and `11n` evidence exist.
