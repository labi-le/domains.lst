#!/bin/sh
# Download a compact murmur binary from the Prerelease-Alpha nightly release.
#
# The default `linux-arm64` asset is the full router build (`--features router`,
# including MASQUE for WARP-FOREIGN). Pass `linux-arm64-vvt` for the smaller build
# without extra-protocols, or another release architecture name.
#
# Usage:
#   fetch-murmur.sh [arch] [tmpdir]

set -eu

ARCH="${1:-linux-arm64}"
TMPDIR="${2:-${TMPDIR:-/tmp}}"
REPO="labi-le/murmur"
TAG="${MURMUR_RELEASE_TAG:-Prerelease-Alpha}"
BASE="https://github.com/${REPO}/releases/download/${TAG}"

mkdir -p "$TMPDIR"

sums=$(curl -sSLf "${BASE}/SHA256SUMS") || {
	echo "could not read SHA256SUMS from ${REPO} ${TAG}" >&2
	exit 1
}

name=$(printf '%s\n' "$sums" | awk -v arch="$ARCH" '
	{
		n = $2
		if (n !~ /\.gz$/) next
		if (index(n, "murmur-" arch "-") != 1) next
		if (arch !~ /-vvt$/ && index(n, "-vvt-") != 0) next
		print n
		exit
	}
')
[ -n "$name" ] || {
	echo "no gzip release asset for architecture $ARCH in ${TAG}" >&2
	exit 1
}
expected=$(printf '%s\n' "$sums" | awk -v name="$name" '$2 == name { print $1; exit }')
echo "asset: $name" >&2

curl -sSLf "${BASE}/${name}" -o "${TMPDIR}/murmur.gz"
gzip -dc "${TMPDIR}/murmur.gz" > "${TMPDIR}/murmur.bin"
chmod +x "${TMPDIR}/murmur.bin"

sha=$(sha256sum "${TMPDIR}/murmur.bin" | cut -d' ' -f1)
size=$(wc -c < "${TMPDIR}/murmur.bin")
gzsha=$(sha256sum "${TMPDIR}/murmur.gz" | cut -d' ' -f1)
rm -f "${TMPDIR}/murmur.gz"
if [ -n "$expected" ] && [ "$gzsha" != "$expected" ]; then
	echo "checksum mismatch for $name: expected $expected, got $gzsha" >&2
	exit 1
fi
echo "binary: ${TMPDIR}/murmur.bin (${size} bytes)" >&2
echo "sha256: ${sha}" >&2

printf '%s\n' "$sha"
