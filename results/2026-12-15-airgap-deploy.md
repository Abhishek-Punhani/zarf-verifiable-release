# Results: air-gapped init and deploy (2026-12-15)

Harness 2: [`hack/airgap-cluster.sh`](../hack/airgap-cluster.sh). The cluster can't reach the internet, and neither can the Zarf CLI. The only inputs are the files in the kit.

## Setup

| | |
|---|---|
| Cluster | kind v0.27.0, one node, Kubernetes v1.32.2, arm64 (colima on macOS) |
| Node isolation | iptables in the node: allow pod (`10.244.0.0/16`) and Service (`10.96.0.0/12`) traffic, REJECT anything else leaving `eth0` outside the kind network; the same for IPv6. Applies to the node (OUTPUT) and to pods (FORWARD). |
| CLI isolation | the Zarf CLI runs in `busybox:1.37.0` attached only to an `--internal` Docker network shared with the node; kubeconfig from `kind get kubeconfig --internal` |
| Zarf | v1.1.0, Linux arm64, built from the `v1.1.0` tag |

**Isolation proofs**, run before and again after the deploy:
- Node: `crictl pull docker.io/library/busybox:1.37.0` fails (`write: operation not permitted` on the DNS lookup). `curl https://ghcr.io` fails (`Could not resolve host`).
- CLI container: `wget http://1.1.1.1/` fails with `Network is unreachable`, while `zarf tools kubectl get nodes` works.

## The kit

| Item | Size | Needed? (from the runs below) |
|---|---|---|
| `zarf` CLI, Linux arm64 | 185 MB (the release binary is 190.6 MB) | yes |
| `zarf-init-arm64-v1.1.0.tar.zst` (GitHub release asset) | 379 MB | yes, for `zarf init` (A2) |
| `zarf-package-demo-arm64-0.1.2.tar.zst` | 6.2 MB | yes |
| Signer policy: **two** identities, one per signer (below) | text | yes for strict verification (A1) |
| kubeconfig | 5.6 KB | access to the cluster |

## 1. The init package's signer (zarf#5743)

Verified offline, with no network:

| `--certificate-identity` | Result |
|---|---|
| `https://github.com/zarf-dev/zarf/.github/workflows/release.yml@refs/tags/v1.1.0` | `verification complete status=SUCCESS` |
| `https://github.com/zarf-dev/zarf/.github/workflows/publish-v1beta1-init-package.yml@refs/tags/v1.1.0` | `no matching CertificateIdentity found` |

The GitHub release asset is a **v1alpha1** init package (no `apiVersion`), signed by `release.yml`. Deploying it logs `WRN v1alpha1 packages are deprecated and do not have long-term support in Zarf v1.0`. The init package that `zarf tools download-init` fetches is signed by `publish-v1beta1-init-package.yml`; that's from harshilv17's run, linked from #5743, not re-run here. **So Zarf v1.1.0 has two init packages with two different signers**, and a consumer has to know which file they hold.

## 2. `zarf init` from the local file, offline

```bash
zarf init /kit/zarf-init-arm64-v1.1.0.tar.zst --confirm --verify \
  --certificate-identity 'https://github.com/zarf-dev/zarf/.github/workflows/release.yml@refs/tags/v1.1.0' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```
Result: `Verified OK`, then injector, seed registry, registry and agent were deployed. `init complete`, 41 s.

## 3. Deploying the app, offline

**v0.1.1: deployed, but the pod didn't start.** Two causes, both mine:
1. **Harness bug.** My first REJECT rule also caught the node's own connections to Service IPs, which are routed via `eth0` before kube-proxy's DNAT. The API server then couldn't call the Zarf agent webhook: `failed calling webhook "agent-pod.zarf.dev" ... dial tcp 10.96.246.187:443: connect: connection refused`. Fixed by allowing the pod and Service ranges; isolation re-proven afterwards.
2. **Chart bug.** After that fix, the image was pulled from the in-cluster registry, but the container failed with `container has runAsNonRoot and image has non-numeric user (nonroot), cannot verify user is non-root`. Fixed in v0.1.2 (UID 65532).

**v0.1.2: an upgrade over v0.1.1, fully offline:**
```bash
zarf package deploy /kit/zarf-package-demo-arm64-0.1.2.tar.zst --confirm --verify \
  --certificate-identity 'https://github.com/Abhishek-Punhani/zarf-verifiable-release/.github/workflows/release.yml@refs/tags/v0.1.2' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

| Check | Result |
|---|---|
| Signature | `Verified OK` |
| Image push to the in-cluster registry | 1.6 s |
| Helm upgrade + wait action | `resource(s) are fully reconciled`; 4 s end to end |
| Pod image (after the Zarf agent rewrote it) | `127.0.0.1:31999/abhishek-punhani/zarf-verifiable-release/api@sha256:2a228f63…`; annotation `zarf.dev/original-image-api` = `ghcr.io/…/api@sha256:2a228f63…` (same digest as the release) |
| Kubelet event | `Successfully pulled image "127.0.0.1:31999/...@sha256:2a228f63..."` |
| App response (Service proxy) | `{"hits":1,"service":"api","version":"0.1.2"}` |
| `zarf package list` | `demo 0.1.2 airgap [api]` and `init v1.1.0 airgap [...]` |

## 4. Ablation: leaving one item out

| ID | Missing | Command | Result |
|---|---|---|---|
| A1 | signer policy, default `--verify` (`if-possible`) | `zarf package inspect definition <pkg>` | **continues unverified:** `WRN package signature not verified; continuing reason=package was signed with keyless method; provide --certificate-identity + --certificate-oidc-issuer to verify` |
| A1b | signer policy, `--verify=always` | same | **stops:** `ERR ... signature verification failed: ... no verification material available` |
| A2 | init package | `zarf init --confirm`, run from an empty directory | **stops:** `ERR this command requires a zarf-init package, but one was not found on the local system. Re-run ... without '--confirm' to download the package` (the download can't work offline) |

**What A1 means:** without the signer policy and without `--verify=always`, a signed package deploys with only a warning. The policy has to travel with the kit, and the docs should tell air-gapped users to always pass `--verify=always` or `--verify` with identities.

## Not tested

- A pod-level egress test. The deployed image is distroless with no shell, so pod egress is covered only by the FORWARD rule, not by a test from inside a pod.
- Removing the CLI itself, or using a different CLI version. A mismatched trust root is E3, in `2026-12-14-v0.1.1.md`.
- amd64.
