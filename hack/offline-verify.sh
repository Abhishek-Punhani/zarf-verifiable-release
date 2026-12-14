#!/usr/bin/env bash
# Offline verification checks for a released Zarf package (harness 1: crypto only).
#
# Prepares inputs on the host (network allowed), then runs every check inside a
# container with no network at all. Exits non-zero if any check does not behave
# as expected.
#
# Usage: hack/offline-verify.sh <host-zarf> <linux-zarf> <package.tar.zst> <identity> <workdir>
set -euo pipefail

HOST_ZARF=$1 LINUX_ZARF=$2 PKG=$3 IDENTITY=$4 WORK=$5
ISSUER=https://token.actions.githubusercontent.com
KIT="$WORK/kit"
rm -rf "$WORK" && mkdir -p "$KIT"
cp "$LINUX_ZARF" "$KIT/zarf" && chmod +x "$KIT/zarf"
cp "$PKG" "$KIT/package.tar.zst"

echo "=== host: fresh TrustedRoot from Sigstore TUF (E2)"
"$HOST_ZARF" tools trusted-root create --with-default-services --out "$KIT/trusted-root-fresh.json"

echo "=== host: extract the package's signature bundle"
"$HOST_ZARF" tools archiver decompress "$PKG" "$WORK/unpacked" >/dev/null
BUNDLE="$WORK/unpacked/zarf.bundle.sig"
jq '{mediaType, tlog: [.verificationMaterial.tlogEntries[] | {logIndex, logId: .logId.keyId, kind: .kindVersion}], tsa: (.verificationMaterial.timestampVerificationData // null), cert: (.verificationMaterial.certificate != null)}' "$BUNDLE"
LOG_ID=$(jq -r '.verificationMaterial.tlogEntries[0].logId.keyId' "$BUNDLE")

echo "=== host: stale TrustedRoot = fresh root without the Rekor key that logged this bundle (E3)"
jq --arg id "$LOG_ID" '.tlogs |= map(select(.logId.keyId != $id))' "$KIT/trusted-root-fresh.json" > "$KIT/trusted-root-stale.json"
echo "tlogs in fresh root: $(jq '.tlogs | length' "$KIT/trusted-root-fresh.json"), in stale root: $(jq '.tlogs | length' "$KIT/trusted-root-stale.json")"

echo "=== host: tampered package = one byte changed in the largest image blob (E6)"
BLOB=$(find "$WORK/unpacked/images/blobs" -type f -exec ls -s {} + | sort -n | tail -1 | awk '{print $2}')
chmod u+w "$BLOB" && printf 'X' | dd of="$BLOB" bs=1 seek=100 conv=notrunc 2>/dev/null
(cd "$WORK/unpacked" && "$HOST_ZARF" tools archiver compress . "$KIT/tampered.tar.zst" >/dev/null)
echo "changed: ${BLOB#"$WORK/unpacked/"}"

cat > "$KIT/checks.sh" <<'IN'
#!/bin/sh
set -u
ISSUER=https://token.actions.githubusercontent.com
fail=0
expect() { # expect pass|fail name -- command...
  want=$1 name=$2; shift 3
  if "$@" >"/tmp/$name.log" 2>&1; then got=pass; else got=fail; fi
  if [ "$got" = "$want" ]; then res=OK; else res=UNEXPECTED; fail=1; fi
  echo "--- $name: expected $want, got $got [$res]"
  grep -E 'ERR|status=|Verified OK|matched|error' "/tmp/$name.log" | sed 's/\x1b\[[0-9;]*m//g' | head -4
}
export ZARF_CACHE=/tmp/zc HOME=/tmp
echo "=== container: prove there is no network"
if wget -q -T 5 -O /dev/null http://1.1.1.1/ 2>/tmp/net.log; then echo "NETWORK REACHABLE - aborting"; exit 2; fi
cat /tmp/net.log
Z=/kit/zarf
expect pass E1-embedded-root    -- $Z package verify /kit/package.tar.zst --certificate-identity "$IDENTITY" --certificate-oidc-issuer $ISSUER
expect pass E2-fresh-root       -- $Z package verify /kit/package.tar.zst --certificate-identity "$IDENTITY" --certificate-oidc-issuer $ISSUER --trusted-root /kit/trusted-root-fresh.json
expect fail E3-stale-root       -- $Z package verify /kit/package.tar.zst --certificate-identity "$IDENTITY" --certificate-oidc-issuer $ISSUER --trusted-root /kit/trusted-root-stale.json
expect fail E6-tampered         -- $Z package verify /kit/tampered.tar.zst --certificate-identity "$IDENTITY" --certificate-oidc-issuer $ISSUER
expect fail E7a-other-signer    -- $Z package verify /kit/package.tar.zst --certificate-identity-regexp '^https://github.com/zarf-dev/zarf/' --certificate-oidc-issuer $ISSUER
expect fail E7b-branch-not-tag  -- $Z package verify /kit/package.tar.zst --certificate-identity-regexp '@refs/heads/' --certificate-oidc-issuer $ISSUER
expect fail E7c-wrong-issuer    -- $Z package verify /kit/package.tar.zst --certificate-identity "$IDENTITY" --certificate-oidc-issuer https://accounts.google.com
exit $fail
IN
chmod +x "$KIT/checks.sh"

echo "=== kit"
ls -la "$KIT"
echo "=== container (--network none)"
docker run --rm --network none -e IDENTITY="$IDENTITY" -v "$KIT:/kit:ro" busybox:1.37.0 /kit/checks.sh
