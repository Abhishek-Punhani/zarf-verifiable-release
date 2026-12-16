# zarf-verifiable-release

A small, end-to-end example of a release that people can verify and deploy with [Zarf](https://github.com/zarf-dev/zarf), online and fully offline.

Work in progress. It's the proof of concept for an LFX mentorship proposal ("Secure software delivery for OpenSSF projects").

## What a release publishes

Push a tag `vX.Y.Z` and [`release.yml`](.github/workflows/release.yml) publishes:

| Artifact | Evidence |
|---|---|
| `api` image, linux/amd64 + linux/arm64 | keyless cosign signature; SLSA build provenance (GitHub attestation, pushed to the registry) |
| Helm chart (OCI), deploying the image **by digest** | keyless cosign signature |
| Zarf package per architecture: the chart + image, pinned by digest, with Zarf-generated SBOMs | keyless signature (`zarf.bundle.sig`) with a Rekor inclusion proof |

The release workflow signs everything itself, so every certificate names `release.yml` and the tag.

## Layout

- `app/`: the Go service and its Dockerfile (base images pinned by digest)
- `chart/demo/`: Helm chart; refuses to render without an image digest
- `zarf.tpl.yaml`: Zarf package definition (v1beta1), rendered at release time with `zarf dev template`
- `results/`: what was tested, with the exact commands and output
- `docs/TESTING.md`: run it yourself, end to end (verify offline, then deploy into an air-gapped cluster)
