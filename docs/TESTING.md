# Test it end to end

This guide plays the consumer of a release, step by step: download the release, verify it with no network, then deploy it into a cluster that has no internet.

Tested on macOS arm64 with Docker on colima. Everything below uses **arm64**; on an amd64 machine, replace `arm64` with `amd64` everywhere.

## 0. Prerequisites

`docker`, `kind`, `kubectl`, `gh` (logged in), `jq`, `curl`, `shasum`.

Docker on colima only mounts your home directory into containers, so keep the work directory under `$HOME`. This guide uses `.work/` in the repo, which is gitignored.

```bash
cd zarf-verifiable-release
```
```bash
export W=$PWD/.work/e2e KIT=$PWD/.work/e2e/kit
```
```bash
mkdir -p $KIT
```

## 1. Get Zarf v1.1.0 and check it against `checksums.txt`

You need two binaries: one for your machine, and a Linux one that runs inside the offline containers. `checksums.txt` is not signed (zarf-dev/zarf#2704), so this check only catches a corrupt download.

```bash
gh release download v1.1.0 --repo zarf-dev/zarf -D $W --pattern 'zarf_v1.1.0_Darwin_arm64' --pattern 'zarf_v1.1.0_Linux_arm64' --pattern checksums.txt --clobber
```
```bash
(cd $W && grep -E ' zarf_v1.1.0_(Darwin|Linux)_arm64$' checksums.txt | shasum -a 256 -c -)
```
```bash
chmod +x $W/zarf_v1.1.0_*_arm64 && cp $W/zarf_v1.1.0_Linux_arm64 $KIT/zarf && $W/zarf_v1.1.0_Darwin_arm64 version
```

## 2. Download the release, like a consumer

```bash
gh release download v0.1.3 --repo Abhishek-Punhani/zarf-verifiable-release -D $W/release --clobber
```
```bash
(cd $W/release && shasum -a 256 -c checksums.txt)
```
```bash
gh release view v0.1.3 --repo Abhishek-Punhani/zarf-verifiable-release
```
The release notes list the image and chart digests and the signer identity you're about to check.

## 3. Offline verification (no network at all)

This runs E1, E2, E3, E6 and E7a–c in `docker run --network none`. It exits non-zero if any check behaves unexpectedly.

```bash
hack/offline-verify.sh $W/zarf_v1.1.0_Darwin_arm64 $KIT/zarf $W/release/zarf-package-demo-arm64-0.1.3.tar.zst 'https://github.com/Abhishek-Punhani/zarf-verifiable-release/.github/workflows/release.yml@refs/tags/v0.1.3' $W/offline
```
Expected: `wget ... Network is unreachable`, then seven lines ending in `[OK]`. E3, the stale trust root, fails with `not enough verified log entries from transparency log: 0 < 1`.

## 4. Which evidence travels in the package (E9)

```bash
hack/evidence-check.sh $W/zarf_v1.1.0_Darwin_arm64 abhishek-punhani/zarf-verifiable-release/api sha256:3e42951d238dce360c62a79228f73d682fd52de4263ecae528f13f96389f3ddf $W/release/zarf-package-demo-arm64-0.1.3.tar.zst $W/e9
```
Expected:
- two `application/vnd.dev.sigstore.bundle.v0.3+json` referrers (the image signature and the SLSA provenance), both `MISSING` from the package;
- the BuildKit `attestation-manifest` entries present;
- `sboms/` present.

## 5. Air-gapped cluster

Download the init package (379 MB) into the kit and check it. If the download stalls, re-run it: `-C -` resumes.

```bash
curl -fL -C - --speed-limit 20000 --speed-time 30 -o $KIT/zarf-init-arm64-v1.1.0.tar.zst https://github.com/zarf-dev/zarf/releases/download/v1.1.0/zarf-init-arm64-v1.1.0.tar.zst
```
```bash
(cd $KIT && grep ' zarf-init-arm64-v1.1.0.tar.zst$' $W/checksums.txt | shasum -a 256 -c -)
```
```bash
cp $W/release/zarf-package-demo-arm64-0.1.3.tar.zst $KIT/
```

Create the cluster, cut it off from the internet, and prove it. If an earlier run is still up, run `hack/airgap-cluster.sh down` first.
```bash
hack/airgap-cluster.sh up $KIT
```
Expected: the `crictl pull` fails, the CLI container's `wget` fails, and `kubectl get nodes` works.

Initialize Zarf from the local init package, verifying zarf-dev's signature. The release asset is signed by `release.yml`, **not** by `publish-v1beta1-init-package.yml`.
```bash
hack/airgap-cluster.sh zarf $KIT init /kit/zarf-init-arm64-v1.1.0.tar.zst --confirm --verify --certificate-identity 'https://github.com/zarf-dev/zarf/.github/workflows/release.yml@refs/tags/v1.1.0' --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Deploy the release, verifying this repo's signature:
```bash
hack/airgap-cluster.sh zarf $KIT package deploy /kit/zarf-package-demo-arm64-0.1.3.tar.zst --confirm --verify --certificate-identity 'https://github.com/Abhishek-Punhani/zarf-verifiable-release/.github/workflows/release.yml@refs/tags/v0.1.3' --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Check the result:
```bash
kubectl --context kind-zvr-airgap -n demo get pods -o jsonpath='{.items[0].spec.containers[0].image}{"\n"}'
```
```bash
kubectl --context kind-zvr-airgap -n demo get --raw '/api/v1/namespaces/demo/services/demo-api:http/proxy/'
```
Expected:
- the image is `127.0.0.1:31999/abhishek-punhani/zarf-verifiable-release/api@sha256:3e42951d…`, the in-cluster registry with the same digest as the release;
- the app answers `{"hits":1,"service":"api","version":"0.1.3"}`.

## 6. Leave things out (ablation)

No signer policy: the default mode continues with only a warning.
```bash
hack/airgap-cluster.sh zarf $KIT package inspect definition /kit/zarf-package-demo-arm64-0.1.3.tar.zst
```
No signer policy with `--verify=always`: it stops.
```bash
hack/airgap-cluster.sh zarf $KIT package inspect definition /kit/zarf-package-demo-arm64-0.1.3.tar.zst --verify=always
```

## 7. Clean up

```bash
hack/airgap-cluster.sh down
```
