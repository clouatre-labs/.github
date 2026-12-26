# Template bench

Tests whether the org issue and PR templates help, using isolated headless Claude runs on public repositories.

- `issues`: does a template lead to better implementation plans?
- `discovery`: do agents find and use the org PR template?

## Run it

Needs `git`, `gh` and `claude`, all signed in. It spends real money and results vary between runs, so it is not part of CI.

```bash
# Compare the issue templates in your working tree with those on main
tools/template-bench/bench.py issues

# Compare with an older version: the four long templates used until #246
tools/template-bench/bench.py issues --baseline 196b527

# Check that agents find the PR template
tools/template-bench/bench.py discovery --runs 10
```

Finished runs are cached in `--out`; pass the same folder to resume. That folder holds transcripts with local paths, so keep it out of any repository. `discovery` lets the agent run a short list of read-only shell commands on your machine.

## Method

**Issues.** Each case in `cases.json` is a merged change to a public repository. Haiku reads the code as it was before the change and writes an issue from a short request, with no template, the baseline templates or the candidate templates. A second Haiku sees only that issue and the code, and returns a plan. Two Opus graders compare the plans with the merged diff, shuffled and without knowing which arm each came from. They count what each plan missed, got wrong or added out of scope.

**Pass rule**, set before the first run: the candidate's mean errors are no higher than the baseline's, and lower than with no template.

**Discovery.** Haiku writes a PR body in a repository, pinned to a commit, that has no template of its own. The repository's `AGENTS.md` is loaded in every arm. The bench records whether the template text appeared in the agent's tool output, and whether the PR body has every heading in order.

## Results, 2026-12-26

Runner `claude-haiku-5-5`, graders `claude-opus-5-6`.

### Issue templates: shorter, not measurably better

The candidate is the current `bug.md` and `change.md`; the baseline is the four longer templates they replaced. 4 cases, 3 runs per arm, 2 graders.

| Mean errors per plan | None | Baseline | Candidate |
|---|---|---|---|
| **All cases** | 2.08 | 1.04 | 1.12 |
| `math-pow-dos` | 2.17 | 0.83 | 1.00 |
| `furet-telemetry` | 3.33 | 2.33 | 1.83 |
| `hwo-session-branch` | 2.00 | 0.67 | 1.17 |
| `judge-429` | 0.83 | 0.33 | 0.50 |
| Median issue length (words) | 1,118 | 1,050 | 828 |

**This run fails the pass rule**: 1.12 is above 1.04. An earlier run passed it, with 1.88, 1.46 and 1.29. That run shared three of these cases; its fourth was a private repository, replaced here so that anyone can reproduce the bench. It also predates the redaction reminder in `bug.md`.

- Candidate against baseline: no detectable difference in either run (p = 0.87 here, 0.82 before), and the sign flipped between them.
- Candidate against no template: fewer errors in both runs (p = 0.05 here, 0.26 before).
- Issues came out 21% shorter than with the baseline here, and 29% shorter before.

### Discovery: agents need to be told where the template is

20 runs per arm, 10 in each of 2 repositories. In every arm, each run that read the template also used every heading.

| Arm | What the agent had | Scratch folder | Under `~/git` |
|---|---|---|---|
| `none` | Nothing about templates | 0/20 | 0/20 |
| `copy` | A copy in the repository's `.github/` | 20/20 | 11/20 |
| `pointer` | The line now in each repository's `AGENTS.md` | 20/20 | 20/20 |
| `old_rule` | A rule to check the local `.github/` folder | 0/20 | 0/20 |
| `new_rule` | A rule to run `gh repo view --json ...` | 20/20 | 20/20 |

In the runs we inspected where a copy went unused, the agent never opened `.github/`. We have not established why the folder matters.

## Limits

- Small samples: 12 plans per arm. Only a large effect would show.
- One runner model, one grader model, one vendor. Copilot and other agents are untested.
- The issue bench measures plans, not finished code, and does not test the wording of the PR template.
- Cases come from this organization's repositories.
