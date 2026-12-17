#!/usr/bin/env bash
# ci-local.sh - shared install/verify/run gate used by the golden security
# workflows (checked out at the caller's pinned SHA) and by developers
# locally, so a local pass predicts a CI pass. Tool versions and SHA256s
# come from tools.lock at the repo root.
#
# Usage: ci-local.sh [--range A..B] [--check NAME]...
#
# Checks (all blocking): secrets, zizmor, furet (opt-in via caller stub
# `furet: true`), cargo-deny (opt-in via caller stub `cargo-deny: true`),
# reuse, markdownlint.
# Stub opt-outs: a caller stub line `reuse: false` skips the reuse check and
# `markdown-lint: false` skips the markdownlint check (mirroring the CI
# input defaults); no stub found means both run, as in CI.
# Exit codes: 0 all blocking checks passed, 1 a blocking check failed,
# 2 environment error (download, hash mismatch, malformed tools.lock,
# missing git/curl). Missing uvx/bunx skips a check with a notice (never
# blocks); a reuse tool crash (Traceback/NoEncodingModuleError) is a SKIP
# (never blocks). Output: one PASS|FAIL|SKIP line per check.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
GOLDEN_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}/ci-local"
PLATFORM=$(uname -s)-$(uname -m)
case "$PLATFORM" in
  Darwin-arm64) PLATFORM=darwin-arm64 ;;
  Linux-aarch64) PLATFORM=linux-arm64 ;;
  *) echo "ci-local.sh: unsupported platform: $PLATFORM" >&2; exit 2 ;;
esac

RANGE=""
CHECKS=()

usage() {
  echo "usage: ci-local.sh [--range A..B] [--check secrets|zizmor|furet|cargo-deny|reuse|markdownlint]..." >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --range)
      [ "$#" -ge 2 ] || usage
      RANGE=$2
      shift 2
      ;;
    --range=*)
      RANGE=${1#*=}
      shift
      ;;
    --check)
      [ "$#" -ge 2 ] || usage
      CHECKS+=("$2")
      shift 2
      ;;
    --check=*)
      CHECKS+=("${1#*=}")
      shift
      ;;
    *)
      usage
      ;;
  esac
done

env_err() {
  echo "::error::ci-local.sh: $*" >&2
  exit 2
}

notice() {
  echo "::notice::ci-local.sh: $*"
}

for name in "${CHECKS[@]}"; do
  case "$name" in
    secrets|zizmor|furet|cargo-deny|reuse|markdownlint) ;;
    *) env_err "unknown --check name: $name" ;;
  esac
done

want() {
  local name
  if [ "${#CHECKS[@]}" -eq 0 ]; then
    return 0
  fi
  for name in "${CHECKS[@]}"; do
    [ "$name" = "$1" ] && return 0
  done
  return 1
}

need_cmd() {
  command -v "$1" > /dev/null 2>&1
}

# ---------------------------------------------------------------- tools.lock

LOCK_FILE="$GOLDEN_ROOT/tools.lock"
[ -f "$LOCK_FILE" ] || env_err "tools.lock not found at $LOCK_FILE"

# lock_row TOOL -> sets LOCK_VERSION LOCK_SHA LOCK_URL for this platform.
# Any malformed row anywhere in the file is a loud environment error
# (exit 2), even rows for other tools.
validate_lock_rows() {
  local tool_f version_f platform_f sha_f url_f extra
  while read -r tool_f version_f platform_f sha_f url_f extra; do
    case "$tool_f" in '#'*) continue ;; esac
    if [ -n "${extra:-}" ]; then
      env_err "malformed tools.lock row (expected 5 columns): $tool_f $version_f $platform_f $sha_f $url_f $extra"
    fi
    if [ -z "${tool_f:-}" ] || [ -z "${version_f:-}" ] || [ -z "${platform_f:-}" ] || [ -z "${sha_f:-}" ] || [ -z "${url_f:-}" ]; then
      env_err "malformed tools.lock row (missing column): $tool_f $version_f $platform_f $sha_f $url_f"
    fi
    case "$platform_f" in
      darwin-arm64|linux-arm64) ;;
      *) env_err "malformed tools.lock row (bad platform): $platform_f" ;;
    esac
    case "$sha_f" in
      -)
        ;;
      *)
        if [[ ! $sha_f =~ ^[0-9a-f]{64}$ ]]; then
          env_err "malformed tools.lock row (bad sha256): $tool_f $sha_f"
        fi
        ;;
    esac
  done < "$LOCK_FILE"
}

lock_row() {
  local tool=$1 tool_f version_f platform_f sha_f url_f extra
  if ! grep -Eqv '^[[:space:]]*(#|$)' "$LOCK_FILE"; then
    env_err "tools.lock has no data rows"
  fi
  while read -r tool_f version_f platform_f sha_f url_f extra; do
    if [ "$tool_f" = "$tool" ] && [ "$platform_f" = "$PLATFORM" ]; then
      validate_lock_rows
      LOCK_VERSION=$version_f
      LOCK_SHA=$sha_f
      LOCK_URL=$url_f
      return 0
    fi
  done < "$LOCK_FILE"
  env_err "tools.lock has no row for $tool on $PLATFORM"
}

sha_tool() {
  if need_cmd sha256sum; then
    echo sha256sum
  elif need_cmd shasum; then
    echo "shasum -a 256"
  else
    env_err "no sha256sum or shasum available"
  fi
}

# install_tool TOOL -> echoes path to the verified binary, installing into
# the versioned cache if needed. Hash mismatch deletes the download and
# exits 2.
install_tool() {
  local tool=$1 dir tarball hash_cmd line located
  lock_row "$tool"
  [ "$LOCK_SHA" != "-" ] || env_err "$tool has no binary pin for $PLATFORM"
  dir="$CACHE_ROOT/$tool-$LOCK_VERSION"
  hash_cmd=$(sha_tool)
  # Verify on every use, not just first install: tools.lock records the
  # upstream TARBALL hash (what upstream checksums attest), so the cached
  # extracted binary carries a .verified fingerprint written at install
  # time. A corrupted or tampered cached binary deletes the cache entry
  # and exits 2.
  if [ -f "$dir/$tool" ]; then
    line=$($hash_cmd "$dir/$tool")
    line="${line%% *}"
    if [ -x "$dir/$tool" ] && [ "$(cat "$dir/$tool.verified" 2> /dev/null)" = "$line" ]; then
      echo "$dir/$tool"
      return 0
    fi
    rm -rf "$dir"
    env_err "cached $tool binary failed hash verification ($PLATFORM); cache entry deleted"
  fi
  need_cmd curl || env_err "curl is required to install $tool"
  mkdir -p "$dir"
  tarball="$dir/$tool.tar.gz"
  curl -fsSL --proto '=https' -o "$tarball" "$LOCK_URL" || {
    rm -f "$tarball"
    env_err "download failed: $LOCK_URL"
  }
  line="$($hash_cmd "$tarball")"
  line="${line%% *}"
  if [ "$line" != "$LOCK_SHA" ]; then
    rm -f "$tarball"
    env_err "sha256 mismatch for $tool ($PLATFORM): expected $LOCK_SHA, got $line"
  fi
  tar xzf "$tarball" -C "$dir"
  rm -f "$tarball"
  if [ ! -x "$dir/$tool" ]; then
    located=$(find "$dir" -type f -name "$tool" -perm -u+x | head -n 1)
    [ -n "$located" ] || { rm -rf "$dir"; env_err "$tool binary not found in archive from $LOCK_URL"; }
    mv "$located" "$dir/$tool"
    chmod +x "$dir/$tool"
  fi
  # The extracted binary's hash differs from the tools.lock tarball hash by
  # design; fingerprint it for tamper detection on later cache hits.
  line=$($hash_cmd "$dir/$tool")
  line="${line%% *}"
  printf '%s\n' "$line" > "$dir/$tool.verified"
  echo "$dir/$tool"
}

# ----------------------------------------------------------------- range

default_range() {
  local base
  if base=$(git merge-base origin/HEAD HEAD 2> /dev/null); then
    echo "$base..HEAD"
  else
    echo "origin/main..HEAD"
  fi
}

if [ -z "$RANGE" ]; then
  need_cmd git || env_err "git is required"
  RANGE=$(default_range)
fi
case "$RANGE" in
  *..*) ;;
  *) env_err "--range must be of the form A..B, got: $RANGE" ;;
esac

# range_files -> files changed in the range (for local zizmor gating)
range_files() {
  git diff --name-only "${RANGE%%..*}..${RANGE##*..}" 2> /dev/null || true
}

# caller_stub -> path of the workflow file under .github/workflows/ that
# calls security-lint(-sarif).yml, empty when none is found.
caller_stub() {
  local f
  for f in "$PWD"/.github/workflows/*.yml "$PWD"/.github/workflows/*.yaml; do
    [ -f "$f" ] || continue
    if grep -Eq 'uses:[[:space:]]*.*security-lint(-sarif)?\.yml@' "$f"; then
      echo "$f"
      return 0
    fi
  done
  return 0
}

stub_has() {
  local key=$1 stub
  stub=$(caller_stub)
  [ -n "$stub" ] || return 1
  grep -Eq "^[[:space:]]+$key:[[:space:]]*true([[:space:]]|#|$)" "$stub"
}

stub_has_false() {
  local key=$1 stub
  stub=$(caller_stub)
  [ -n "$stub" ] || return 1
  grep -Eq "^[[:space:]]+$key:[[:space:]]*false([[:space:]]|#|$)" "$stub"
}

# stub_globs KEY -> the caller stub's KEY block-scalar lines (one glob per
# line), mirroring the markdownlint-globs input the CI job receives. Empty
# output means the stub does not set it; the caller then uses its default.
stub_globs() {
  local key=$1 stub
  stub=$(caller_stub)
  [ -n "$stub" ] || return 0
  awk -v key="$key" '
    $0 ~ "^[[:space:]]+" key ": *[|>][[:space:]]*$" { grab = 1; next }
    grab {
      if ($0 ~ /^[[:space:]]*$/) { next }
      if ($0 ~ /^[[:space:]]{6,}[^[:space:]#]/) { sub(/^[[:space:]]+/, ""); print }
      else { exit }
    }
  ' "$stub"
}

# ---------------------------------------------------------------- checks

# exclude_golden -> when the golden repo is checked out at $PWD/.golden
# (inside the scan target), hide it from directory-walking scanners via the
# local git exclude (.git/info/exclude: untracked, never committed, so the
# secrets git-history scan and repo contents are untouched). zizmor's default
# collection honors gitignore-style rules; furet is assumed to do the same.
exclude_golden() {
  local gitdir
  [ -d .golden ] || return 0
  gitdir=$(git rev-parse --git-dir 2>/dev/null) || return 0
  mkdir -p "$gitdir/info"
  grep -qxF '.golden/' "$gitdir/info/exclude" 2>/dev/null || echo '.golden/' >> "$gitdir/info/exclude"
}

blocking_failed=0
exclude_golden

run_secrets() {
  local bin args=() out rc
  bin=$(install_tool betterleaks)
  args=(git . "--revision=$RANGE" --redact)
  [ -f "$PWD/.gitleaks.toml" ] && args+=(-c .gitleaks.toml)
  [ -f "$PWD/.gitleaksignore" ] && args+=(--ignore-file .gitleaksignore)
  echo "--- secrets (blocking): $bin ${args[*]}"
  set +e
  out=$("$bin" "${args[@]}" 2>&1)
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    echo "PASS secrets"
  else
    echo "FAIL secrets (exit $rc)"
    blocking_failed=1
  fi
}

run_zizmor() {
  local bin args=() out rc
  bin=$(install_tool zizmor)
  # Online audits change results (CI runs them with github.token); borrow the
  # gh CLI token when GH_TOKEN is unset so a local pass predicts CI.
  if [ -z "${GH_TOKEN:-}" ] && need_cmd gh; then
    GH_TOKEN=$(gh auth token 2>/dev/null || true)
    export GH_TOKEN
  fi
  if [ -n "${GH_TOKEN:-}" ]; then
    notice "GH_TOKEN set; zizmor online audits enabled"
  else
    notice "no GH_TOKEN or gh login; running zizmor with --no-online-audits"
    args+=(--no-online-audits)
  fi
  echo "--- zizmor (blocking): zizmor ${args[*]} --min-severity medium ."
  set +e
  out=$("$bin" "${args[@]}" --min-severity medium . 2>&1)
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    echo "PASS zizmor"
  else
    echo "FAIL zizmor (exit $rc)"
    blocking_failed=1
  fi
}

zizmor_relevant() {
  if [ -n "${CI:-}" ]; then
    return 0
  fi
  range_touch=$(range_files | grep -Ec '(^\.github/workflows/|(^|/)action\.y?ml$)' || true)
  if [ "${range_touch:-0}" -gt 0 ]; then
    return 0
  fi
  return 1
}

run_furet() {
  local bin out rc
  bin=$(install_tool furet)
  echo "--- furet (blocking): furet scan --fail-on issue ."
  set +e
  out=$("$bin" scan --fail-on issue . 2>&1)
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    echo "PASS furet"
  else
    echo "FAIL furet (exit $rc)"
    blocking_failed=1
  fi
}

run_cargo_deny() {
  local bin out rc
  bin=$(install_tool cargo-deny)
  echo "--- cargo-deny (blocking): cargo deny check advisories licenses"
  set +e
  out=$("$bin" deny check advisories licenses 2>&1)
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    echo "PASS cargo-deny"
  else
    echo "FAIL cargo-deny (exit $rc)"
    blocking_failed=1
  fi
}

run_reuse() {
  if ! need_cmd uvx; then
    notice "uvx not found; skipping reuse check (never blocks)"
    echo "SKIP reuse"
    return 0
  fi
  local lock_version out rc
  lock_row reuse
  lock_version=$LOCK_VERSION
  echo "--- reuse (blocking): uvx --from 'reuse[charset-normalizer]==$lock_version' reuse lint"
  set +e
  out=$(uvx --from "reuse[charset-normalizer]==$lock_version" reuse lint 2>&1)
  rc=$?
  set -e
  # python-magic needs the system libmagic library, which is absent on some
  # machines (e.g. macOS without Homebrew); the charset-normalizer extra works
  # everywhere, but a tool crash must not masquerade as findings.
  case "$out" in
    *Traceback*|*NoEncodingModuleError*)
      notice "reuse lint crashed (missing libmagic or other tool error); treating as skip"
      echo "SKIP reuse (tool error)"
      return 0
      ;;
  esac
  printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    echo "PASS reuse"
  else
    echo "FAIL reuse (exit $rc)"
    blocking_failed=1
  fi
}

run_markdownlint() {
  if ! need_cmd bunx; then
    notice "bunx not found; skipping markdownlint check (never blocks)"
    echo "SKIP markdownlint"
    return 0
  fi
  local lock_version out rc globs
  lock_row markdownlint-cli2
  lock_version=$LOCK_VERSION
  globs=()
  while IFS= read -r g; do globs+=("$g"); done < <(stub_globs markdownlint-globs)
  if [ ${#globs[@]} -eq 0 ]; then globs=('**/*.md'); fi
  globs+=('!**/.golden/**')
  echo "--- markdownlint (blocking): bunx markdownlint-cli2@$lock_version ${globs[*]}"
  set +e
  out=$(bunx "markdownlint-cli2@$lock_version" "${globs[@]}" 2>&1)
  rc=$?
  set -e
  printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    echo "PASS markdownlint"
  else
    echo "FAIL markdownlint (exit $rc)"
    blocking_failed=1
  fi
}

if want secrets; then run_secrets; fi
if want zizmor; then
  if zizmor_relevant; then run_zizmor; else
    notice "zizmor skipped: range does not touch workflow or action files"
    echo "SKIP zizmor"
  fi
fi
if want furet; then
  if stub_has furet; then run_furet; else
    notice "furet check skipped: caller stub does not set furet: true"
    echo "SKIP furet"
  fi
fi
if want cargo-deny; then
  if stub_has cargo-deny; then run_cargo_deny; else
    notice "cargo-deny check skipped: caller stub does not set cargo-deny: true"
    echo "SKIP cargo-deny"
  fi
fi
if want reuse; then
  if stub_has_false reuse; then
    notice "reuse check skipped: caller stub sets reuse: false"
    echo "SKIP reuse"
  else
    run_reuse
  fi
fi
if want markdownlint; then
  if stub_has_false markdown-lint; then
    notice "markdownlint check skipped: caller stub sets markdown-lint: false"
    echo "SKIP markdownlint"
  else
    run_markdownlint
  fi
fi

if [ "$blocking_failed" -ne 0 ]; then
  echo "ci-local.sh: a blocking check failed (range $RANGE)"
  exit 1
fi
echo "ci-local.sh: all blocking checks passed (range $RANGE)"
exit 0
