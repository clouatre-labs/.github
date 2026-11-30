#!/usr/bin/env bash
# Installs Chrome for Testing's chrome-headless-shell, pinned by version and
# SHA256, and exports its path. Called by action.yml; see docs/golden-workflows.md.
set -euo pipefail

version=${SETUP_CHROME_VERSION:?SETUP_CHROME_VERSION is required}
sha256_arm64=${SETUP_CHROME_SHA256_LINUX_ARM64:?SETUP_CHROME_SHA256_LINUX_ARM64 is required}
sha256_linux64=${SETUP_CHROME_SHA256_LINUX64:?SETUP_CHROME_SHA256_LINUX64 is required}

case "$(uname -s)-$(uname -m)" in
  Linux-aarch64) platform=linux-arm64; sha256=$sha256_arm64 ;;
  Linux-x86_64) platform=linux64; sha256=$sha256_linux64 ;;
  *) echo "::error::setup-chrome supports Linux aarch64 and x86_64 only ($(uname -s)-$(uname -m))." >&2; exit 1 ;;
esac

# SETUP_CHROME_URL overrides the download location (tests, mirrors).
url=${SETUP_CHROME_URL:-https://storage.googleapis.com/chrome-for-testing-public/$version/$platform/chrome-headless-shell-$platform.zip}
dir="$RUNNER_TEMP/chrome-headless-shell-$platform"
bin="$dir/chrome-headless-shell"

# Runtime libraries of the headless shell, Debian package names with the
# time_t 64-bit transition (Ubuntu 24.04+ and 26.04).
libs=(
  libasound2t64 libatk-bridge2.0-0t64 libatk1.0-0t64 libatspi2.0-0t64
  libcairo2 libcups2t64 libdbus-1-3 libdrm2 libgbm1 libglib2.0-0t64
  libnspr4 libnss3 libpango-1.0-0 libx11-6 libx11-xcb1 libxcb1
  libxcomposite1 libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2
  libexpat1 libgtk-3-0t64 libudev1 libvulkan1
  ca-certificates fonts-liberation
)

if [[ ! -x "$bin" ]]; then
  zip="$RUNNER_TEMP/chrome-headless-shell-$platform.zip"
  curl -fsSL -o "$zip" "$url"
  echo "$sha256  $zip" | sha256sum -c - > /dev/null
  rm -rf "$dir"
  unzip -q "$zip" -d "$RUNNER_TEMP"
  chmod +x "$bin"
  rm -f "$zip"
fi

# The libraries are installed only when the binary does not start: hosted
# runner images ship them, the bare oci-arm image does not.
if ! "$bin" --version > /dev/null 2>&1; then
  apt=(apt-get)
  command -v sudo > /dev/null && apt=(sudo apt-get)
  "${apt[@]}" update -qq
  "${apt[@]}" install -y -qq --no-install-recommends "${libs[@]}"
fi

"$bin" --version
echo "chrome-bin=$bin" >> "$GITHUB_OUTPUT"
echo "CHROME_BIN=$bin" >> "$GITHUB_ENV"
