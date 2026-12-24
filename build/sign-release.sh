#!/bin/sh
# build/sign-release.sh — assemble the release manifest and OpenPGP-sign it with
# sigillum, so afmpeg verifies it via gitlab.com/phpboyscout/signing.
#
# From the built ffmpeg-wasi-*.wasm(.gz) assets in the working directory it produces:
#   THIRD_PARTY_NOTICES.txt must already be there, from the `notices` job.
#   provenance.json    — what went into the build (versions, per-variant licence)
#   checksums.txt      — SHA-256 of every published asset, provenance.json included
#   checksums.txt.sig  — an ASCII-armored OpenPGP detached signature over checksums.txt
#   release.asc        — the OpenPGP public key (for the operator to publish via WKD)
#
# Signing uses the dedicated ffmpeg-wasi KMS key via sigillum's aws-kms backend, which
# resolves credentials from the OIDC web-identity env (AWS_ROLE_ARN +
# AWS_WEB_IDENTITY_TOKEN_FILE) — only this project's tag pipeline can sign.
# `sigillum` must be on PATH (the go-tools image carries it). MIT orchestration.
set -eu

: "${CI_COMMIT_TAG:?set CI_COMMIT_TAG, e.g. n8.1.2-4}"
: "${CI_COMMIT_SHA:?set CI_COMMIT_SHA}"
: "${SIGNING_KEY_ALIAS:?set SIGNING_KEY_ALIAS, e.g. alias/ffmpeg-wasi-release-signing-v2}"
: "${AWS_REGION:?set AWS_REGION}"
# The OpenPGP UID + creation time are FIXED so every mint reproduces the same key
# fingerprint — the one afmpeg pins. Do not change without rotating the pinned key.
: "${SIGNING_KEY_NAME:?set SIGNING_KEY_NAME}"
: "${SIGNING_KEY_EMAIL:?set SIGNING_KEY_EMAIL}"
: "${SIGNING_KEY_CREATED:?set SIGNING_KEY_CREATED (RFC3339)}"

# Resolve from build/ffmpeg-version.txt rather than re-deriving from the tag, so
# provenance.json records what was actually built and cannot disagree with it
# (spec 0035 D3). The tag has already been reconciled against the file by the
# `ffmpeg-version` job, so on a release the two agree by construction.
HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
FFMPEG_VERSION="$(sh "$HERE/ffmpeg-version.sh")"

# 1. Provenance manifest. (Kept in lock-step with afmpeg's Provenance schema.)
cat > provenance.json <<PROV
{
  "ffmpeg_version": "${FFMPEG_VERSION}",
  "build_tag": "${CI_COMMIT_TAG}",
  "commit": "${CI_COMMIT_SHA}",
  "variants": {
    "lgpl": { "file": "ffmpeg-wasi-lgpl.wasm", "license": "LGPL-2.1-or-later", "h264_encode": "openh264", "profile": "lean" },
    "gpl":  { "file": "ffmpeg-wasi-gpl.wasm",  "license": "GPL-2.0-or-later",  "h264_encode": "libx264",  "profile": "lean" },
    "intermediate-lgpl": { "file": "ffmpeg-wasi-intermediate-lgpl.wasm", "license": "LGPL-2.1-or-later", "h264_encode": "openh264", "profile": "intermediate" },
    "intermediate-gpl":  { "file": "ffmpeg-wasi-intermediate-gpl.wasm",  "license": "GPL-2.0-or-later",  "h264_encode": "libx264",  "profile": "intermediate" },
    "driver-linux-amd64-lgpl": { "file": "ffmpeg-wasi-driver-linux-amd64-lgpl", "license": "LGPL-2.1-or-later", "h264_encode": "openh264", "profile": "lean" },
    "driver-linux-amd64-gpl":  { "file": "ffmpeg-wasi-driver-linux-amd64-gpl",  "license": "GPL-2.0-or-later",  "h264_encode": "libx264",  "profile": "lean" },
    "driver-linux-amd64-intermediate-lgpl": { "file": "ffmpeg-wasi-driver-linux-amd64-intermediate-lgpl", "license": "LGPL-2.1-or-later", "h264_encode": "openh264", "profile": "intermediate" },
    "driver-linux-amd64-intermediate-gpl":  { "file": "ffmpeg-wasi-driver-linux-amd64-intermediate-gpl",  "license": "GPL-2.0-or-later",  "h264_encode": "libx264",  "profile": "intermediate" },
    "driver-linux-amd64-full-lgpl": { "file": "ffmpeg-wasi-driver-linux-amd64-full-lgpl", "license": "LGPL-2.1-or-later", "h264_encode": "openh264", "profile": "full", "av1_encode": "libsvtav1" },
    "driver-linux-amd64-full-gpl":  { "file": "ffmpeg-wasi-driver-linux-amd64-full-gpl",  "license": "GPL-2.0-or-later",  "h264_encode": "libx264",  "profile": "full", "av1_encode": "libsvtav1", "hevc_encode": "libx265" }
  },
  "h264_patent_note": "Both variants encode H.264 from self-compiled sources (openh264/libx264), outside Cisco's binary patent grant; shipped under the AVC pool's royalty-free volume tier. See docs/explanation/licensing.md.",
  "tooling_license": "MIT"
}
PROV

# 2. Checksums over every published asset — provenance.json included, so the one
#    signature over checksums.txt transitively certifies the whole release set
#    (the wasm modules AND the native Backend-B drivers, spec 0028 D-0028-D).
sha256sum ffmpeg-wasi-lgpl.wasm ffmpeg-wasi-lgpl.wasm.gz \
  ffmpeg-wasi-gpl.wasm ffmpeg-wasi-gpl.wasm.gz \
  ffmpeg-wasi-intermediate-lgpl.wasm ffmpeg-wasi-intermediate-lgpl.wasm.gz \
  ffmpeg-wasi-intermediate-gpl.wasm ffmpeg-wasi-intermediate-gpl.wasm.gz \
  ffmpeg-wasi-driver-linux-amd64-lgpl ffmpeg-wasi-driver-linux-amd64-lgpl.gz \
  ffmpeg-wasi-driver-linux-amd64-gpl ffmpeg-wasi-driver-linux-amd64-gpl.gz \
  ffmpeg-wasi-driver-linux-amd64-intermediate-lgpl ffmpeg-wasi-driver-linux-amd64-intermediate-lgpl.gz \
  ffmpeg-wasi-driver-linux-amd64-intermediate-gpl ffmpeg-wasi-driver-linux-amd64-intermediate-gpl.gz \
  ffmpeg-wasi-driver-linux-amd64-full-lgpl ffmpeg-wasi-driver-linux-amd64-full-lgpl.gz \
  ffmpeg-wasi-driver-linux-amd64-full-gpl ffmpeg-wasi-driver-linux-amd64-full-gpl.gz \
  provenance.json THIRD_PARTY_NOTICES.txt > checksums.txt

# An engine missing from the notices would ship without its licence texts.
checked=0
while read -r _ asset; do
  case "$asset" in
    *.gz) continue ;;
    ffmpeg-wasi-*) ;;
    *) continue ;;
  esac
  grep -qF "$asset (" THIRD_PARTY_NOTICES.txt \
    || { echo "sign-release: THIRD_PARTY_NOTICES.txt does not cover $asset" >&2; exit 1; }
  checked=$((checked + 1))
done < checksums.txt
[ "$checked" -gt 0 ] || { echo "sign-release: checksums.txt names no engine" >&2; exit 1; }

# 3. Mint the OpenPGP public key from KMS. Fixed name/email/created → deterministic
#    fingerprint matching afmpeg's embedded key.
sigillum keys mint --backend aws-kms --key-id "$SIGNING_KEY_ALIAS" --kms-region "$AWS_REGION" \
  --name "$SIGNING_KEY_NAME" --email "$SIGNING_KEY_EMAIL" --created "$SIGNING_KEY_CREATED" \
  --output release.asc

# 4. Detached OpenPGP signature over checksums.txt (RSA-4096 via KMS, in CI only).
sigillum sign checksums.txt --backend aws-kms --key-id "$SIGNING_KEY_ALIAS" --kms-region "$AWS_REGION" \
  --public-key release.asc --output checksums.txt.sig

echo "signed checksums.txt -> checksums.txt.sig (${SIGNING_KEY_EMAIL})"
