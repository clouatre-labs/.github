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
# Default mode (no --check) mirrors CI gating: stub opt-outs (`reuse: false`,
# `markdown-lint: false`) skip those checks, furet and cargo-deny need their
# stub opt-in lines, and zizmor runs only when the range touches workflow or
# action files. Explicit --check NAME always runs that check, bypassing the
# stub and relevance gates, exactly as the CI jobs do.
# Exit codes: 0 all blocking checks passed, 1 a blocking check failed,
# 2 environment error (download, hash mismatch, malformed tools.lock,
# missing git/curl). Missing uvx skips reuse with a notice locally and
# missing bunx/npx skips markdownlint locally; under GITHUB_ACTIONS a
# missing runtime FAILs the check instead (CI must not silently skip).
# Output: one PASS|FAIL|SKIP line per check.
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
    --check)
      [ "$#" -ge 2 ] || usage
      CHECKS+=("$2")
      shift 2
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

# bash 3.2 (macOS /bin/bash) aborts under set -u on an empty array
# expansion; guard every expansion this way.
checks() {
  if [ "${#CHECKS[@]}" -gt 0 ]; then
    printf '%s\n' "${CHECKS[@]+"${CHECKS[@]}"}"
  fi
}

for name in $(checks); do
  case "$name" in
    secrets|zizmor|furet|cargo-deny|reuse|markdownlint) ;;
    *) env_err "unknown --check name: $name" ;;
  esac
done

# explicit mode: --check given at least once; those checks always run.
explicit=0
if [ "${#CHECKS[@]}" -gt 0 ]; then
  explicit=1
fi

want() {
  local name
  if [ "$explicit" -eq 0 ]; then
    return 0
  fi
  for name in "${CHECKS[@]+"${CHECKS[@]}"}"; do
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

# lock_row TOOL -> sets LOCK_TAG LOCK_VERSION LOCK_SHA LOCK_URL for this
# platform. LOCK_TAG is the exact upstream release tag; LOCK_VERSION strips
# a leading v for consumers wanting a bare version (cache key, uvx, bunx).
# LOCK_URL is derived from the tag via a per-tool asset-name template.
# Any malformed row anywhere in the file is a loud environment error
# (exit 2), even rows for other tools.
validate_lock_rows() {
  local tool_f tag_f platform_f sha_f extra
  while read -r tool_f tag_f platform_f sha_f extra; do
    case "$tool_f" in '#'*) continue ;; esac
    if [ -n "${extra:-}" ]; then
      env_err "malformed tools.lock row (expected 4 columns): $tool_f $tag_f $platform_f $sha_f $extra"
    fi
    if [ -z "${tool_f:-}" ] || [ -z "${tag_f:-}" ] || [ -z "${platform_f:-}" ] || [ -z "${sha_f:-}" ]; then
      env_err "malformed tools.lock row (missing column): $tool_f $tag_f $platform_f $sha_f"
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
  local tool=$1 tool_f tag_f platform_f sha_f extra base os
  if ! grep -Eqv '^[[:space:]]*(#|$)' "$LOCK_FILE"; then
    env_err "tools.lock has no data rows"
  fi
  while read -r tool_f tag_f platform_f sha_f extra; do
    if [ "$tool_f" = "$tool" ] && [ "$platform_f" = "$PLATFORM" ]; then
      validate_lock_rows
      LOCK_TAG=$tag_f
      LOCK_VERSION=${tag_f#v}
      LOCK_SHA=$sha_f
      base="https://github.com"
      case "$tool" in
        betterleaks)
          os=${PLATFORM%%-*}
          LOCK_URL="$base/betterleaks/betterleaks/releases/download/$LOCK_TAG/betterleaks_${LOCK_VERSION}_${os}_arm64.tar.gz"
          ;;
        zizmor)
          case "$PLATFORM" in
            darwin-arm64) LOCK_URL="$base/zizmorcore/zizmor/releases/download/$LOCK_TAG/zizmor-aarch64-apple-darwin.tar.gz" ;;
            linux-arm64) LOCK_URL="$base/zizmorcore/zizmor/releases/download/$LOCK_TAG/zizmor-aarch64-unknown-linux-gnu.tar.gz" ;;
          esac
          ;;
        cargo-deny)
          case "$PLATFORM" in
            darwin-arm64) LOCK_URL="$base/EmbarkStudios/cargo-deny/releases/download/$LOCK_TAG/cargo-deny-$LOCK_TAG-aarch64-apple-darwin.tar.gz" ;;
            linux-arm64) LOCK_URL="$base/EmbarkStudios/cargo-deny/releases/download/$LOCK_TAG/cargo-deny-$LOCK_TAG-aarch64-unknown-linux-musl.tar.gz" ;;
          esac
          ;;
        furet)
          case "$PLATFORM" in
            darwin-arm64) LOCK_URL="$base/clouatre-labs/furet.sh/releases/download/$LOCK_TAG/furet-$LOCK_VERSION-aarch64-apple-darwin.tar.gz" ;;
            linux-arm64) LOCK_URL="$base/clouatre-labs/furet.sh/releases/download/$LOCK_TAG/furet-$LOCK_VERSION-aarch64-unknown-linux-gnu.tar.gz" ;;
          esac
          ;;
        *)
          LOCK_URL=""
          ;;
      esac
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
# the version+content-keyed cache if needed. Hash mismatch deletes the
# download and exits 2.
install_tool() {
  local tool=$1 dir tarball hash_cmd line located
  lock_row "$tool"
  [ "$LOCK_SHA" != "-" ] || env_err "$tool has no binary pin for $PLATFORM"
  # Key the cache by version AND the first 12 hex of the tarball hash, so a
  # tools.lock sha correction (same version, different bytes) forces a fresh
  # download instead of reusing a tarball known to be wrong.
  dir="$CACHE_ROOT/$tool-$LOCK_VERSION-${LOCK_SHA:0:12}"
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

# range_files -> files changed in the range (for default-mode zizmor gating)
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

# stub_scalar KEY -> the caller stub's single-line scalar value for KEY
# (e.g. `zizmor-config: zizmor.yml`). Empty output means the stub does not
# set it; the caller then uses its default.
stub_scalar() {
  local key=$1 stub line
  stub=$(caller_stub)
  [ -n "$stub" ] || return 0
  line=$(grep -E "^[[:space:]]+$key:[[:space:]]*[^[:space:]#|]" "$stub" | head -n 1 || true)
  [ -n "$line" ] || return 0
  line=${line#*"$key":}
  line=$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]+//')
  printf '%s\n' "$line"
  return 0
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

blocking_failed=0

run_secrets() {
  local bin args=() out rc
  bin=$(install_tool betterleaks)
  args=(git . "--revision=$RANGE" --redact)
  [ -f "$PWD/.gitleaks.toml" ] && args+=(-c .gitleaks.toml)
  [ -f "$PWD/.gitleaksignore" ] && args+=(--ignore-file .gitleaksignore)
  echo "--- secrets (blocking): $bin ${args[*]}"
  set +e
  out=$("$bin" "${args[@]+"${args[@]}"}" 2>&1)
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
  local bin tok config out rc
  bin=$(install_tool zizmor)
  # Online audits change results (CI runs them with github.token); borrow
  # the gh CLI token when GH_TOKEN is unset. The token is applied as a
  # per-command env prefix to zizmor only and is never exported, so no
  # child process other than zizmor ever sees it.
  tok=${GH_TOKEN:-}
  if [ -z "$tok" ] && need_cmd gh; then
    tok=$(gh auth token 2> /dev/null || true)
  fi
  if [ -n "$tok" ]; then
    notice "GitHub token available; zizmor online audits enabled"
  else
    notice "SKIP zizmor (no GitHub token; CI runs it)"
    echo "SKIP zizmor"
    return 0
  fi
  config=$(stub_scalar zizmor-config)
  echo "--- zizmor (blocking): zizmor --min-severity medium ."
  set +e
  if [ -n "$config" ]; then
    out=$(GH_TOKEN="$tok" "$bin" --config "$config" --min-severity medium . 2>&1)
  else
    out=$(GH_TOKEN="$tok" "$bin" --min-severity medium . 2>&1)
  fi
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
  local bin log out rc
  bin=$(install_tool furet)
  if [ -n "${FURET_SARIF_OUT:-}" ]; then
    # SARIF mode: the file is the scan report on stdout, the human log is
    # on stderr; keep the gate on the exit code either way.
    echo "--- furet (blocking): furet scan --output sarif --fail-on issue . (SARIF: $FURET_SARIF_OUT)"
    log=$(mktemp)
    set +e
    "$bin" scan --output sarif --fail-on issue . > "$FURET_SARIF_OUT" 2> "$log"
    rc=$?
    set -e
    if [ -s "$log" ]; then cat "$log"; fi
    rm -f "$log"
  else
    echo "--- furet (blocking): furet scan --fail-on issue ."
    set +e
    out=$("$bin" scan --fail-on issue . 2>&1)
    rc=$?
    set -e
    [ "$rc" -eq 0 ] || printf '%s\n' "$out"
  fi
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
  printf '%s\n' "$out"
  if [ "$rc" -eq 0 ]; then
    echo "PASS reuse"
  else
    echo "FAIL reuse (exit $rc)"
    blocking_failed=1
  fi
}

run_markdownlint() {
  local runner_cmd lock_version out rc globs
  lock_row markdownlint-cli2
  lock_version=$LOCK_VERSION
  if need_cmd bunx; then
    runner_cmd=bunx
  elif need_cmd npx; then
    runner_cmd=npx
  elif [ -n "${GITHUB_ACTIONS:-}" ]; then
    # CI must never silently skip a blocking check for a missing runtime.
    echo "FAIL markdownlint (no bunx or npx on a CI runner)"
    blocking_failed=1
    return 0
  else
    notice "bunx and npx not found; skipping markdownlint check (never blocks)"
    echo "SKIP markdownlint"
    return 0
  fi
  globs=()
  while IFS= read -r g; do globs+=("$g"); done < <(stub_globs markdownlint-globs)
  if [ "${#globs[@]}" -eq 0 ]; then globs=('**/*.md'); fi
  globs+=('!**/.golden/**')
  # CI lints a clean checkout of the commit; locally, lint a clean export of
  # the pushed commit so untracked or gitignored files (worktrees,
  # node_modules) never cause a result CI would not see.
  local dir=. rev=${RANGE##*..}
  if [ -z "${GITHUB_ACTIONS:-}" ]; then
    dir=$(mktemp -d)
    git archive "${rev:-HEAD}" | tar -x -C "$dir"
  fi
  echo "--- markdownlint (blocking): $runner_cmd markdownlint-cli2@$lock_version ${globs[*]}"
  set +e
  if [ "$runner_cmd" = npx ]; then
    out=$(cd "$dir" && npx --yes "markdownlint-cli2@$lock_version" "${globs[@]+"${globs[@]}"}" 2>&1)
  else
    out=$(cd "$dir" && bunx "markdownlint-cli2@$lock_version" "${globs[@]+"${globs[@]}"}" 2>&1)
  fi
  rc=$?
  set -e
  [ "$dir" = . ] || rm -rf "$dir"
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
  # Explicit --check zizmor always runs (CI decides relevance itself);
  # default mode keeps the changed-files relevance gate.
  if [ "$explicit" -eq 1 ] || zizmor_relevant; then run_zizmor; else
    notice "zizmor skipped: range does not touch workflow or action files"
    echo "SKIP zizmor"
  fi
fi
if want furet; then
  if [ "$explicit" -eq 1 ] || stub_has furet; then run_furet; else
    notice "furet check skipped: caller stub does not set furet: true"
    echo "SKIP furet"
  fi
fi
if want cargo-deny; then
  if [ "$explicit" -eq 1 ] || stub_has cargo-deny; then run_cargo_deny; else
    notice "cargo-deny check skipped: caller stub does not set cargo-deny: true"
    echo "SKIP cargo-deny"
  fi
fi
if want reuse; then
  if [ "$explicit" -eq 0 ] && stub_has_false reuse; then
    notice "reuse check skipped: caller stub sets reuse: false"
    echo "SKIP reuse"
  else
    run_reuse
  fi
fi
if want markdownlint; then
  if [ "$explicit" -eq 0 ] && stub_has_false markdown-lint; then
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
