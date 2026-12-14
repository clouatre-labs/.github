# REPO-STANDARDS

This file is the shared baseline for every repository in `clouatre-labs`.
Fleet repos keep only a thin `docs/REPO-STANDARDS.md` listing their
repo-specific artifacts; org-wide methodology and golden workflows live in
this repository (`ORG-STANDARDS.md`, `docs/golden-workflows.md`).

## Runner Policy

- **Private repositories**: every job runs on the org self-hosted
  `oci-arm` runner. GitHub-hosted labels (`ubuntu-*`, `windows-*`,
  `macos-*`) are forbidden because hosted minutes are billed. Add new
  private repos to the `oci-arm-private` runner group.
- **Public repositories**: every job runs on GitHub-hosted
  `ubuntu-26.04-arm`. Self-hosted runners are forbidden on public repos.
- `ci.yml` selects the runner dynamically via
  `github.event.repository.visibility == 'public' && 'ubuntu-26.04-arm'
  || 'oci-arm'`, so derived repos pass CI regardless of visibility and
  never bill hosted minutes when private.
- The `oci-arm` image is minimal: jobs install pinned tools via setup
  actions, never on the host. `.github/actionlint.yaml` declares
  `oci-arm` for local `actionlint` runs.

## Branch Protection

Org-wide settings (squash-only merges, auto-merge, delete branch on
merge, labels, and root community files) are synced by
`clouatre-labs/.github`. Two ruleset layers protect `main`:

1. **Org ruleset `Main Branch Protection`**: enforces pull requests,
   signed commits, no force-push/deletion, and the `DCO` check.
2. **Repo ruleset**: requires only the aggregate `CI Result` check
   (new CI jobs are added to `ci-result`'s `needs`, never to the
   ruleset):

```bash
REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner)
gh api "repos/$REPO/rulesets" -X POST --input - <<'EOF'
{
  "name": "Protect main branch",
  "target": "branch",
  "enforcement": "active",
  "conditions": {
    "ref_name": { "include": ["refs/heads/main"], "exclude": [] }
  },
  "rules": [{
    "type": "required_status_checks",
    "parameters": {
      "strict_required_status_checks_policy": true,
      "required_status_checks": [{ "context": "CI Result" }]
    }
  }]
}
EOF
```

## Decisions

- **Golden workflows over per-repo copies.** Commitlint, TruffleHog,
  zizmor, REUSE, markdownlint, runner-policy, and setup actions live
  once in `clouatre-labs/.github`, pinned by full commit SHA; weekly
  drift is checked by `golden-drift-audit.yml`.
- **Single required check `CI Result`.** `ci.yml` calls the golden
  `lint-commits` and `security-lint` workflows; `security-lint` runs
  TruffleHog (verified-secret scan), zizmor, REUSE, markdownlint-cli2,
  and the runner-policy audit. Callers uploading zizmor findings as
  SARIF use `security-lint-sarif.yml` instead.
- **Renovate config lives at `.github/renovate.json`**, extending the
  org preset `local>clouatre-labs/.github//default`. There is no root
  `renovate.json`.
- **Zizmor suppressions are allowed where genuinely needed.** Fleet
  repos carry `.github/zizmor.yml` with targeted suppressions
  (typically `ref-version-mismatch`); no repo claims zero suppressions.
- **Org-inherited issue and PR templates.** `clouatre-labs/.github`
  provides default issue templates and `PULL_REQUEST_TEMPLATE.md` to
  every org repo, eliminating per-repo copies.
