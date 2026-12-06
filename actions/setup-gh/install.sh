#!/usr/bin/env bash
# Installs the GitHub CLI, pinned by version and SHA256, and adds it to PATH.
# The oci-arm runner image has no gh, and a gh installed on the runner host is
# outside review, so each job installs its own copy. SHA256 values come from
# the official `gh_<version>_checksums.txt` release asset. Called by
# action.yml; see docs/golden-workflows.md.
set -euo pipefail

version=${SETUP_GH_VERSION:?SETUP_GH_VERSION is required}
sha256_arm64=${SETUP_GH_SHA256_LINUX_ARM64:?SETUP_GH_SHA256_LINUX_ARM64 is required}
sha256_linux64=${SETUP_GH_SHA256_LINUX64:?SETUP_GH_SHA256_LINUX64 is required}

case "$(uname -s)-$(uname -m)" in
  Linux-aarch64) platform=linux_arm64; sha256=$sha256_arm64 ;;
  Linux-x86_64) platform=linux_amd64; sha256=$sha256_linux64 ;;
  *) echo "::error::setup-gh supports Linux aarch64 and x86_64 only ($(uname -s)-$(uname -m))." >&2; exit 1 ;;
esac

url="https://github.com/cli/cli/releases/download/v$version/gh_${version}_$platform.tar.gz"
tarball="$RUNNER_TEMP/gh.tar.gz"
dir="$RUNNER_TEMP/gh-cli"

curl -fsSL -o "$tarball" "$url"
echo "$sha256  $tarball" | sha256sum -c -
rm -rf "$dir"
mkdir -p "$dir"
tar -xzf "$tarball" -C "$dir" --strip-components=1
rm -f "$tarball"

echo "$dir/bin" >> "$GITHUB_PATH"
