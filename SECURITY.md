# Security Policy

## Reporting Security Issues

If you discover a security vulnerability, please **do not** open a public issue.

Instead, please report it privately:

1. **GitHub Security Advisories** - Use the "Security" tab in the affected repository
2. **Direct contact** - Reach out via <https://github.com/clouatre>

Please include:

- Description of the vulnerability
- Steps to reproduce
- Potential impact
- Any suggested fixes (if available)

## Response Timeline

- We will acknowledge your report within 48 hours
- We will provide a detailed response within 5 business days
- We will work with you to understand and address the issue

## Disclosure Policy

- Please allow reasonable time for us to address the issue before public disclosure
- We will credit you in the fix (unless you prefer to remain anonymous)

Thank you for helping keep Clouatre Labs projects secure.

## Organization Automation Security Decisions

### The `org-app` environment

The `org-app` environment in this repository protects the organization-level
App credentials used by automation workflows (`ORG_APP_PRIVATE_KEY` and
`ORG_APP_CLIENT_ID`). These credentials allow repository administration,
issues, pull requests, and contents writes across the organization.

Audit finding MED-4 split the scheduled path in
`.github/workflows/apply-org-settings.yml` into two jobs: an unprivileged
`audit` job (dry-run, no environment) and a privileged `apply` job that
targets the `org-app` environment. The split is kept. The reviewer gate that
MED-4 added in front of `apply` was removed on purpose: this organization has
a single human actor, so a required review only ever blocked the owner, and
because the schedule was excluded from `apply`, repositories created between
pushes silently drifted from the desired state (two repos in Nov 2026). The
schedule now runs `apply` directly. It executes the same committed script with
the same App token as the push path, so it grants no new capability; it only
re-applies the committed desired state. The dry-run
`audit` job remains available through manual dispatch.

### OrganizationAdmin bypass-always on org rulesets (INFO-1)

Organization administrators can always bypass organization rulesets
(INFO-1). This is accepted: two-factor authentication is enforced
organization-wide, and administrators are the operators of this automation by
design.
