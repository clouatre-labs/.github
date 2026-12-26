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
   ruleset). `clouatre-labs/.github` also has a `code_scanning` rule:
   CodeQL must report no error alert and no security alert rated high
   or above. Create the `CI Result` rule with:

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

- **Golden workflows over per-repo copies.** Commitlint, betterleaks,
  zizmor, REUSE, markdownlint, runner-policy, and setup actions live
  once in `clouatre-labs/.github`, pinned by full commit SHA; weekly
  drift is checked by `golden-drift-audit.yml`.
- **Single required check `CI Result`.** `ci.yml` calls the golden
  `lint-commits` and `security-lint` workflows; `security-lint` runs
  betterleaks (secret scan), zizmor, REUSE, markdownlint-cli2,
  and the runner-policy audit. Callers uploading zizmor findings as
  SARIF use `security-lint-sarif.yml` instead.
- **Renovate config lives at `.github/renovate.json`**, extending the
  org preset `local>clouatre-labs/.github//default`. There is no root
  `renovate.json`.
- **Zizmor suppressions are allowed where genuinely needed.** Fleet
  repos carry `.github/zizmor.yml` with targeted suppressions
  (typically `ref-version-mismatch`); no repo claims zero suppressions.
- **Org-inherited issue and PR templates.** `clouatre-labs/.github` is
  the only source: issue templates in `.github/ISSUE_TEMPLATE/` (GitHub
  does not inherit them from a root `ISSUE_TEMPLATE/`) and
  `PULL_REQUEST_TEMPLATE.md`. Keep no per-repo copies: a valid template
  or `config.yml` in a repo's own `.github/ISSUE_TEMPLATE/` turns off
  every org issue template there. Two exceptions, both deliberate:
  `llm-agent-experiments` and `reversibility-benchmark` keep a full local
  set because each has a template of its own; `decisions-judge-mcp`,
  `math-mcp-learning-server`, `setup-goose-action` and
  `setup-kiro-action` keep `.github/PULL_REQUEST_TEMPLATE.md` because
  their OpenSSF badge entries link to it. Each repo's `AGENTS.md` tells
  agents to run `gh repo view --json issueTemplates,pullRequestTemplates`, because
  inherited files never appear in a clone. Before changing a template, run
  [the template bench](../tools/template-bench/README.md).
