# Golden Workflow Methodology

This org standardizes CI through reusable golden workflows in
`clouatre-labs/.github`:

- `lint-commits.yml` - commitlint over the caller's commit range. Callers pass
  the `pull_request` SHAs; on `push` they are empty and the golden falls
  back to the push's `before` and `after`, so no caller needs per-event
  expressions. The head SHA is fetched with the job token only when the
  checkout does not already hold it (private callers).
- `app-commit.yml` - commits a job's working-tree changes to the caller's
  branch as the org GitHub App (see App commits below).
- `security-lint.yml` / `security-lint-sarif.yml` - secret scanning
  (betterleaks, the scanner pinned in `tools.lock`), zizmor audit, REUSE
  compliance, markdownlint, and an opt-in
  furet scan. Both variants run every check through `scripts/ci-local.sh
  --check <name>` from the `.golden` checkout at the caller's pinned SHA, so
  CI and local runs share one code path (see Run locally below). `-sarif` is
  a thin wrapper: it calls `security-lint.yml` with `zizmor: false`,
  `furet: false` and `aggregate: false` (the `$` self-repository reference
  resolves against this repo at the running commit, even cross-repo; the `./` form would
  resolve against the caller and fail), then adds the SARIF-uploading zizmor
  job, a furet SARIF job (`Furet scan (SARIF)`), and the single `Security
  Result` aggregate for the caller. The base carries the `runner-policy`
  audit, so the wrapper inherits it through the base call. Every job,
  including the audit, runs on the caller's `label` input (default
  `oci-arm`). The furet job is opt-in (`furet: false` default); callers
  flip it on. A version bump updates `tools.lock` only: ci-local.sh installs
  the furet release pinned there; the `furet-version` and `furet-sha256`
  inputs were removed. The new `aggregate` input (default `true`) gates the
  `Security Result` job so nested callers can avoid a duplicate aggregate.
- `tools.lock` - the pinned tool manifest (tool, upstream release tag,
  platform, SHA256 per row) that `scripts/ci-local.sh` installs and verifies
  from (asset URLs are derived from the tag column); Renovate keeps the tag
  and SHA256 columns current via customManagers in `.github/renovate.json`,
  grouping all rows into one manually merged "golden tools lock" PR; the
  zizmor and reuse jobs read their versions from it. See Run locally below.
- `runner-watchdog.yml` - alerts when `oci-arm` runs stay queued past 20
  minutes; takes a `label` input (default `ubuntu-26.04-arm`, hosted, so it
  works when self-hosted is down; private callers pass `oci-arm`).
- `actions/setup-chrome` - composite action that installs a pinned,
  SHA256-verified Chrome for Testing `chrome-headless-shell` and exports
  `CHROME_BIN` (see Setup Chrome below).
- `actions/setup-gh` - composite action that installs a pinned, SHA256-verified
  `gh` CLI and adds it to PATH (see Setup gh below).

## Design rules

- Golden workflows are reusable via `workflow_call` with a `runner_label` input.
  Runner policy, no exceptions: public repos pass a GitHub-hosted label
  (`ubuntu-26.04-arm`; self-hosted runners on public repos let fork PRs run
  code on your hardware), private repos pass `oci-arm`.
- Top-level and job-level `permissions` blocks are always present and minimal.
- All actions are pinned to full commit SHA.
- Checkout steps set `persist-credentials: false`; read-only jobs never
  persist the runner token.
- Secrets are never forwarded with `secrets: inherit`; callers pass a named
  secret map with `required: true` so a missing secret fails loudly.
- SARIF publishing happens only in golden workflows; fleet repo stubs never
  upload SARIF directly.
- Golden workflows are reusable via `workflow_call` with a `runner_label`
  input when they are whole jobs; a tool install that belongs inside a job is
  a composite action under `actions/<name>/action.yml`.
- Golden workflow pins end with a `# main` version comment
  (`uses: clouatre-labs/.github/.github/workflows/x.yml@<sha> # main`). Renovate
  disables a pin that is a bare SHA without a version comment
  (`skipReason: unversioned-reference`), so without the comment nothing
  updates the pin. With it, the org Renovate preset follows this repo's
  `main` head and opens one grouped, auto-merged `digest` PR per repo when
  the head moves. The preset exempts these pins from `minimumReleaseAge` and
  the weekly schedule (`matchDepNames: clouatre-labs/.github`), because the
  `github-digest` datasource ages a branch pin against the head commit date,
  so the default three-day soak would always hold an active hub. zizmor
  reports a `# main` pin that lags `main` as
  `ref-version-mismatch`, so each caller lists its stub files under the
  `ref-version-mismatch` and `stale-action-refs` ignores in
  `.github/zizmor.yml`.
- Golden workflow pin alignment is audited weekly by
  `golden-drift-audit.yml` in this repo for public repositories: it compares
  each public repo's `.github/workflows/*.yml@SHA` and `actions/*@SHA` pins
  against the head commit of this repo's `main` branch (the target Renovate
  follows). A `# main` pin is drift only when it differs from that head and
  its pinned commit is more than 7 days old (an API failure counts as old),
  so routine golden commits awaiting Renovate do not fail the audit; pins
  without `# main` are reported as untracked. On either, it
  opens one issue per affected repo and fails so CI Result goes red.
  Remediation is manual (GPG-signed commits); Renovate handles routine bumps
  between audits. Private repositories are
  audited separately from a private ops workflow using a short-lived org
  GitHub App token so private repository names and workflow paths never
  appear in public Actions logs.

## Run locally

`scripts/ci-local.sh` runs the same checks as the golden security workflows,
at the exact versions pinned in `tools.lock`, so a local pass predicts a CI
pass - the CI jobs call the same script with `--check <name>` from a
`.golden` checkout. It parses `tools.lock`, downloads each binary into
`${XDG_CACHE_HOME:-$HOME/.cache}/ci-local/<tool>-<version>-<12 hex of the
row hash>/` and verifies its SHA256 before first use (and on every use); a
mismatch deletes the download and exits 2, and a corrected hash in
`tools.lock` keys a fresh cache entry.

```sh
bash scripts/ci-local.sh                       # all checks, default range
bash scripts/ci-local.sh --range A..B          # explicit commit range
bash scripts/ci-local.sh --check secrets       # one check, repeatable
```

Checks: all six block — `secrets` (betterleaks), `zizmor`, `furet` and
`cargo-deny` when opted in via the caller stub, and `reuse` and
`markdownlint`. The default
range is `$(git merge-base origin/HEAD HEAD)..HEAD`, falling back to
`origin/main..HEAD`. Default mode (no `--check`) mirrors CI gating: zizmor
runs only when the range touches `.github/workflows/` or `**/action.y*ml`,
furet and cargo-deny need their stub opt-in lines, and `reuse: false` or
`markdown-lint: false` stub lines skip those checks exactly as the CI inputs
do. An explicit `--check NAME` always runs that check, bypassing the stub
and relevance gates, exactly as the CI jobs do. Zizmor needs a GitHub token
for online audits (`GH_TOKEN`, else `gh auth token`), applied to the zizmor
command only; without any token it prints `SKIP zizmor (no GitHub token; CI
runs it)` and never blocks. Missing `uvx` skips reuse and missing `bunx`
(and `npx`, the CI fallback) skips markdownlint locally; under
`GITHUB_ACTIONS` a missing runtime FAILs the check instead — CI must not
silently skip. A furet run with `FURET_SARIF_OUT=<path>` set also
writes the SARIF report there; the log and the exit code stay the same (this
is how the SARIF wrapper uploads findings).

Output is one summary line per check (`PASS`, `FAIL` or `SKIP`).
Exit codes: `0` every blocking check passed, `1` a blocking check failed,
`2` environment error (download failure, hash mismatch, malformed
`tools.lock`, missing `git`/`curl`).

Opt-in checks need nothing new: the same stub line that turns them on in CI
(`furet: true` / `cargo-deny: true` in the caller workflow under
`.github/workflows/`) turns them on locally in default mode.

CI Result in this repo also self-tests the gate on every PR and push: the
`Shellcheck ci-local`, `Secrets smoke` and `Furet smoke` jobs in
`ci-result.yml` run shellcheck over `ci-local.sh`, a `--check secrets --range
HEAD~1..HEAD` smoke run, and the furet check on a clean and a failing sample.

## Org dependency contract

The golden workflows live only in this repo; `aptu-dev` repos pin them
cross-org (its `.github` workflow fork was removed 2026-11-21 after it
drifted). Rules that keep that dependency headache-free:

- One hub, one direction: fleet repos may pin this repo; this repo must
  never pin aptu-dev workflow files (the `APTU_DEV_PAT` used by
  `golden-drift-audit.yml` is read-only and degrades gracefully).
- This repo stays public and is treated as the longest-lived org asset.
- Decommission runbook (if the hub must ever move): copy the 9 files under
  `.github/workflows/` into the new org's `.github`, sweep all fleet pins to
  the new SHAs (the pin-audit loop in `golden-drift-audit.yml` enumerates
  them), point the audit's hub at the new repo. Bounded, mechanical, no
  CI downtime during the migration since pins are immutable SHAs.

## Fleet rollout playbook

Inventory the org's repositories, copy the golden workflows into the org
`.github` repo, open one stub PR per repo (weekly cron, `workflow_dispatch`,
minimal permissions, job `uses` the org `.github` workflow at a full commit
SHA with a trailing `# main` comment, and the stub files listed under the
`ref-version-mismatch` and `stale-action-refs` ignores in
`.github/zizmor.yml`), squash-merge on green; drift self-heals via org
Renovate preset pinning and the runner-policy audit.

## App commits (`app-commit.yml`)

Checks out the caller repository, runs the caller's `prepare-command` (the
command that generates the files) and commits whatever changed under `paths`
to the caller's branch through the GraphQL `createCommitOnBranch` mutation,
authenticated as the org GitHub App. A called workflow is its own job on a
fresh runner, so the generation must happen inside it; files written by the
calling job never reach it. The
commit is GitHub-signed (satisfies required-signature rulesets) and its push
triggers CI, unlike `GITHUB_TOKEN` pushes. The commit logic is a Python
(stdlib) block inlined in the workflow, so the golden needs nothing but the
caller checkout. It exits 0 without an API call when nothing changed, sends
additions (base64 contents) and deletions, reads the expected head immediately
before writing, retries once when the branch moved (STALE_DATA) and fails
non-zero on any GraphQL error.

Inputs: `paths` (required), `message` (required), `prepare-command`
(optional), `app-client-id` (required,
pass `vars.ORG_APP_CLIENT_ID`), `runner-label` (default `ubuntu-26.04-arm`,
subject to the runner policy above). Secret: `ORG_APP_PRIVATE_KEY` (required).
The App token is scoped to the calling repository with `contents: write` only.

Identity: one org GitHub App (`clouatre-labs-org-admin`), one organization
secret `ORG_APP_PRIVATE_KEY` and one organization variable
`ORG_APP_CLIENT_ID`, both with visibility `all repositories`. The App is
installed on every repository and is already a bypass actor on the `main`
ruleset (13365825), so no per-repository credential, environment, or ruleset
edit is needed. Create both once, org level:

```sh
gh secret set ORG_APP_PRIVATE_KEY --org clouatre-labs --visibility all < app.pem
gh variable set ORG_APP_CLIENT_ID --org clouatre-labs --visibility all \
  --body "<client id>"
```

Until both exist, the expressions below evaluate to empty and callers fail at
the token step. Any repository, present or future, can call this workflow with two
lines:

```yaml
    with:
      app-client-id: ${{ vars.ORG_APP_CLIENT_ID }}
    secrets:
      ORG_APP_PRIVATE_KEY: ${{ secrets.ORG_APP_PRIVATE_KEY }}
```

Onboarding a repository:

- Add one job that uses this repo's `.github/workflows/app-commit.yml` pinned
  to a full commit SHA, passing `prepare-command` (the command that writes the
  files), `paths`, `message`, `app-client-id` and the `ORG_APP_PRIVATE_KEY`
  secret. Nothing else: no org settings change, no environment, no artifact.

  ```yaml
    commit:
      uses: clouatre-labs/.github/.github/workflows/app-commit.yml@<full SHA>
      with:
        prepare-command: python3 -m pipeline
        paths: web/data
        message: chore(data): refresh menus
        app-client-id: ${{ vars.ORG_APP_CLIENT_ID }}
        runner-label: oci-arm
      secrets:
        ORG_APP_PRIVATE_KEY: ${{ secrets.ORG_APP_PRIVATE_KEY }}
  ```

  The calling job must grant `permissions: contents: read` (the golden only
  lowers it): without it the checkout of a private repository fails.
  `prepare-command` runs unquoted through an `env:` block: one command with
  arguments, no pipes or redirects. The value is authored in the caller's own
  workflow file; the App token is minted only after the command succeeded.
- The workflow sets no `environment`. Public repos that want a reviewer gate
  may set their own environment on the calling job.

Rules:

- `github.event.repository.name` must be populated by the triggering event
  (`push`, `workflow_dispatch`, and `schedule` all populate it, so scheduled
  workflows can call `app-commit.yml` directly).
- Pass `ORG_APP_PRIVATE_KEY` by name. `secrets: inherit` also works but hands
  every org secret the caller holds to the called workflow; keep the mapping
  explicit.
- Fork-triggered runs never receive secrets, so outside pull requests cannot
  mint the App token. Anyone with write access to any repository can; that is
  the accepted cost of zero onboarding.
- Never store the key as a repository or environment secret again. An
  environment secret shadows the org secret of the same name, so after
  creating the org secret delete every copy, starting with this repo:
  `gh secret delete ORG_APP_PRIVATE_KEY --repo clouatre-labs/.github --env org-app`.
  The `org-app` environment stays for its reviewer gate; the
  `apply-org-*.yml` jobs need no YAML change.

Key rotation (one place, zero downtime): generate a second private key on the
App (an App may hold several), run
`gh secret set ORG_APP_PRIVATE_KEY --org clouatre-labs --visibility all` with
the new PEM, confirm one caller run, then delete the old key on the App.

## Setup Chrome (`actions/setup-chrome`)

One step for a job that drives a headless browser from the standard library
(no npm, no Playwright; jobs with Playwright keep `playwright install`):

```yaml
      - uses: clouatre-labs/.github/actions/setup-chrome@<full SHA>
      - run: python3 scripts/smoke.py   # reads CHROME_BIN
```

- Always downloads the pinned `chrome-headless-shell` to `RUNNER_TEMP`; never
  trusts a Chrome on PATH. The bare `oci-arm` image has none, and Ubuntu's
  `chromium-browser` is a snap wrapper the runner user cannot run.
- Installs the runtime libraries through `apt-get` (with `sudo` when present)
  only when the binary does not start, so hosted images skip `apt`.
- Chrome for Testing publishes no checksums. `version`, `sha256-linux-arm64`
  and `sha256-linux64` are the action's defaults; bump the three together,
  computing each SHA256 from the archive at
  `https://storage.googleapis.com/chrome-for-testing-public/<version>/<platform>/chrome-headless-shell-<platform>.zip`,
  and cross-check the version against
  `https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json`.
  A job may override the inputs to test another version.
- Output `chrome-bin` is the binary path; `CHROME_BIN` is exported for later
  steps. Linux aarch64 and x86_64 only. `unzip`, `curl` and `sha256sum` must
  exist (they do on hosted images and on the `oci-arm` host).
- The action runs on every pull request here (`ci-result.yml`, job Setup
  Chrome) against the hosted image; `tests/test_setup_chrome.py` covers the
  install script's checksum failure.

## Setup gh (`actions/setup-gh`)

One step for a job that needs `gh` on the `oci-arm` image (which has none);
replaces the inline tarball step that `runner-watchdog.yml` and
`security-lint.yml` used to carry:

```yaml
      - uses: clouatre-labs/.github/actions/setup-gh@<full SHA>
```

- Downloads `gh_<version>_<platform>.tar.gz` from the `cli/cli` release to
  `RUNNER_TEMP`, verifies the SHA256 before extracting, and prepends
  `RUNNER_TEMP/gh-cli/bin` to `PATH`. No caching, no outputs. A gh installed on
  the runner host is unreviewed, so each job installs its own copy.
- Inputs `version`, `sha256-linux-arm64` and `sha256-linux64` have defaults
  (`2.106.1` at the time of writing); take the digests from the official
  `gh_<version>_checksums.txt` release asset and bump all three together.
- Callers in other repos must reference
  `clouatre-labs/.github/actions/setup-gh@<full commit SHA>`, like any other
  action here. Linux aarch64 and x86_64 only; needs `curl`, `tar` and
  `sha256sum`.

## Cloudflare Workers deploys

Cloudflare Workers does not yet support native GitHub Actions OIDC trusted
publishing (`cloudflare/workers-sdk` discussion #11434 remains open). Until
Cloudflare ships native OIDC, CI/CD deploys authenticate `wrangler deploy`
with a Cloudflare API token and account ID rather than adopting a
third-party STS token broker (any future broker would need explicit vetting
and full-SHA pinning).

- **Secrets and scoping**: store `CLOUDFLARE_API_TOKEN` as a least-privilege
  repository or `production` environment secret scoped to Workers Scripts
  Edit on the target account/worker, rather than sharing a broad org-wide
  token. Keep `CLOUDFLARE_ACCOUNT_ID` as an organization or environment
  variable/secret as appropriate.
- **Environment gates**: deploy from a `production` GitHub Environment
  restricted to the `main` branch. Public repositories on GitHub Team plan
  should add required reviewers to `production`; private repositories on
  GitHub Team plan do not support required reviewers on environments, so
  they rely on the `main` branch deployment policy plus passing CI checks.

## Gotchas

- Reference reusable workflows by full commit SHA - never a blob URL, tag, or
  short SHA (zizmor flags this as `impostor-commit`); API-created commits
  need a `Signed-off-by:` trailer to satisfy DCO.
Reusable workflows in a private `.github` repo cannot be called across
organizations, so each org carries its own copy.
