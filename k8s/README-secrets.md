# k8s secrets

No private key or cookie value is committed in `k8s/*.yaml`. Create these Secrets
host-side before `kubectl apply`.

## r30-identity-tls (r30-tls-front.yaml, V2611-486)

Mounted by the `r30-tls-front` Deployment at `/etc/nginx/certs`.

```bash
kubectl -n smalt create secret tls r30-identity-tls \
  --cert=<r30-leaf.crt> --key=<r30-leaf.key> --dry-run=client -o yaml | kubectl apply -f -
```

The leaf is minted by the smalt CA flow (`scripts/gen_dev_cert.sh`). The previously
committed key is compromised by history: rotate the leaf and re-issue.

## smalt-release-cookie (smalt-backend.yaml, V2611-487)

Consumed via `secretKeyRef` (`RELEASE_COOKIE`, key `cookie`).

```bash
kubectl -n default create secret generic smalt-release-cookie \
  --from-literal=cookie="$(openssl rand -hex 16)" --dry-run=client -o yaml | kubectl apply -f -
```

`smalt-backend.yaml` carries only the placeholder `replace-me-before-apply`.
`smalt-backend.gen.yaml` is generated (source `priv/smalt-k8s.ttl`, ggen
smalt-k8s-pack template) and emits no cookie Secret; the Secret is created
host-side with the command above.
