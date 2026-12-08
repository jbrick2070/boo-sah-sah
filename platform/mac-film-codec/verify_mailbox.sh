#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-codec-mailbox.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
xcrun metal -c platform/mac-film-codec/CodecKernels.metal -o "$tmp/kernels.air"
xcrun metallib "$tmp/kernels.air" -o "$tmp/codec.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -DBOO_CODEC_VERIFY platform/mac-film-codec/FilmCodec.mm platform/mac-film-codec/CodecMailbox.mm platform/mac-film-codec/verify_mailbox.mm -framework Foundation -framework CoreMedia -framework CoreVideo -framework VideoToolbox -framework Metal -o "$tmp/verify"
"$tmp/verify" "$tmp/codec.metallib"
