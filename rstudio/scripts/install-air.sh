#!/bin/bash
set -eo pipefail

# renovate: datasource=github-releases depName=posit-dev/air
AIR_VERSION="0.13.0"

# Download the CLI
AIR_URL="https://github.com/posit-dev/air/releases/download/${AIR_VERSION}/air-x86_64-unknown-linux-gnu.tar.gz"
AIR_ARCHIVE=$(basename "${AIR_URL}")
TMP_DIR=$(mktemp -d)
curl -fsSL "${AIR_URL}" -o "${TMP_DIR}/${AIR_ARCHIVE}"

# Checksum
AIR_CHECKSUM_URL="${AIR_URL}.sha256"
AIR_SHA256=$(curl -fsSL "${AIR_CHECKSUM_URL}" | cut -d ' ' -f 1)
echo "${AIR_SHA256}  ${TMP_DIR}/${AIR_ARCHIVE}" | sha256sum --check --strict

# Install air
tar -xzf "${TMP_DIR}/${AIR_ARCHIVE}" -C "${TMP_DIR}" --strip-components=1
install -m 0755 "${TMP_DIR}/air" /usr/local/bin/air
rm -rf "${TMP_DIR}"
