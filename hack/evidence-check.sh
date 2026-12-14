#!/usr/bin/env bash
# E9: which image-level evidence exists in the registry, and which of it ends up
# inside the Zarf package.
#
# Usage: hack/evidence-check.sh <host-zarf> <registry-repo> <image-index-digest> <package.tar.zst> <workdir>
#   registry-repo: e.g. abhishek-punhani/zarf-verifiable-release/api (on ghcr.io)
set -euo pipefail
Z=$1 REPO=$2 DIGEST=$3 PKG=$4 WORK=$5
rm -rf "$WORK" && mkdir -p "$WORK"
TOKEN=$(curl -fsS "https://ghcr.io/token?scope=repository:${REPO}:pull" | jq -r .token)
api() { curl -fsS -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.list.v2+json" "https://ghcr.io/v2/${REPO}/$1"; }

echo "=== registry: what the image index contains"
api "manifests/${DIGEST}" | jq -r '.manifests[] | "\(.digest)  \(.platform.os)/\(.platform.architecture)  \(.annotations["vnd.docker.reference.type"] // "image")"'

echo "=== registry: OCI referrers of the image index (Referrers API)"
api "referrers/${DIGEST}" | tee "$WORK/referrers.json" | jq -r '.manifests[]? | "\(.digest)  \(.artifactType)"'

echo "=== registry: tags (old cosign scheme would be sha256-<digest>.sig / .att)"
api "tags/list" | jq -r '.tags[]'

echo "=== package: what Zarf put in images/index.json"
"$Z" tools archiver decompress "$PKG" "$WORK/pkg" >/dev/null
jq -r '.manifests[] | "\(.digest)  \(.mediaType)  ref=\(.annotations["org.opencontainers.image.ref.name"] // "-")"' "$WORK/pkg/images/index.json"

echo "=== package: are any referrer digests present as blobs?"
for d in $(jq -r '.manifests[]?.digest' "$WORK/referrers.json"); do
  if [ -f "$WORK/pkg/images/blobs/sha256/${d#sha256:}" ]; then echo "PRESENT  $d"; else echo "MISSING  $d"; fi
done

echo "=== package: top-level files"
(cd "$WORK/pkg" && ls)
echo "=== package: SBOM files"
"$Z" tools archiver decompress "$WORK/pkg/sboms.tar" "$WORK/sboms" >/dev/null 2>&1 || true
ls "$WORK/sboms" 2>/dev/null || true
