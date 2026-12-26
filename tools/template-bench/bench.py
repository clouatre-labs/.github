#!/usr/bin/env python3
"""Bench the org issue and PR templates with isolated headless Claude runs.

Method, pass rule and results: README.md. Needs git, gh and claude, all signed in.
Finished runs are cached in --out, so a stopped bench resumes where it left off.
"""

import argparse
import json
import random
import re
import statistics
import subprocess
import tarfile
import tempfile
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CASES = json.loads((HERE / "cases.json").read_text())
ISSUE_ARMS = ("none", "baseline", "candidate")
DISCOVERY_ARMS = ("none", "copy", "pointer", "old_rule", "new_rule")
ERRORS = ("missed", "wrong", "scope")
STRINGS = {"type": "array", "items": {"type": "string"}}


def obj(keys):
    return {"type": "object", "properties": {k: STRINGS for k in keys}, "required": list(keys)}


PLAN = obj(("files", "steps", "tests", "unchanged", "assumptions", "questions"))


def sh(*cmd, cwd=None, **kw):
    return subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True, **kw).stdout


def claude(prompt, cwd, model, tools, *extra, fmt="json"):
    """Run headless Claude without user settings, MCP servers or skills."""
    cmd = ["claude", "-p", "--model", model, "--setting-sources", "project", "--strict-mcp-config",
           "--no-session-persistence", "--disable-slash-commands", "--tools", tools,
           "--output-format", fmt, *extra]
    for attempt in (1, 2):
        done = subprocess.run(cmd, input=prompt, cwd=cwd, capture_output=True, text=True, check=False)
        if done.returncode == 0:
            break
        if attempt == 2:
            raise RuntimeError(f"claude failed twice: {(done.stderr or done.stdout)[-400:]}")
    if fmt == "json":
        return json.loads(done.stdout)
    return [json.loads(line) for line in done.stdout.splitlines() if line.startswith("{")]


def cached(path, make):
    if path.exists():
        return json.loads(path.read_text())
    value = make()
    path.write_text(json.dumps(value))
    return value


def templates_at(ref):
    """Issue templates in this repo at a git ref, or in the working tree when ref is empty."""
    if not ref:
        files = sorted((ROOT / ".github/ISSUE_TEMPLATE").glob("*.md"))
        return {f.name: f.read_text() for f in files}
    names = sh("git", "ls-tree", "-r", "--name-only", ref, cwd=ROOT).split("\n")
    return {Path(n).name: sh("git", "show", f"{ref}:{n}", cwd=ROOT)
            for n in names if re.fullmatch(r"(\.github/)?ISSUE_TEMPLATE/[^/]+\.md", n)}


def export(case, name, out):
    """Export the code before the merged change, without agent files or git history."""
    clone, tree = out / "clones" / name, out / "trees" / name
    if not tree.exists():
        if not clone.exists():
            sh("git", "clone", "-q", f"https://github.com/{case['repo']}", str(clone))
        archive = out / f"{name}.tar"
        sh("git", "archive", "-o", str(archive), case["base"], cwd=clone)
        tree.mkdir(parents=True)
        with tarfile.open(archive) as tar:
            tar.extractall(tree, filter="data")
        archive.unlink()
        for agent_file in ("AGENTS.md", "CLAUDE.md", ".claude", ".github"):
            subprocess.run(["rm", "-rf", str(tree / agent_file)], check=True)
    return tree, sh("git", "diff", case["base"], case["merge"], cwd=clone)


def write_and_plan(name, arm, n, tree, templates, args):
    if arm == "none":
        form = "Use whatever structure you judge best."
    else:
        form = "Pick the template that fits and fill it in.\n" + "\n".join(
            f"=== {f}\n{body}" for f, body in templates[arm].items())
    run = args.out / "runs" / f"{name}-{arm}-{n}"
    issue = cached(run.with_suffix(".issue.json"), lambda: claude(
        "Write a GitHub issue for the repository in the current directory, so that another developer "
        "can implement it without asking you anything. Read the code first. Output only the issue body "
        f"in markdown.\n\nRequest: {CASES['issues'][name]['request']}\n\n{form}",
        tree, args.runner, "Read,Grep,Glob"))
    plan = cached(run.with_suffix(".plan.json"), lambda: claude(
        "You are the developer assigned this GitHub issue, in the repository in the current directory. "
        "Read the code, then return your implementation plan. Do not write code. List every assumption "
        "you had to make and every question you would need answered.\n\n"
        f"<issue>\n{issue['result']}\n</issue>",
        tree, args.runner, "Read,Grep,Glob", "--json-schema", json.dumps(PLAN)))
    return {"arm": arm, "n": n, "words": len(issue["result"].split()), "plan": plan["structured_output"],
            "cost": issue["total_cost_usd"] + plan["total_cost_usd"]}


def blind(runs, seed):
    """Shuffle runs behind neutral ids, in a different order for each grader."""
    order = list(runs)
    random.Random(seed).shuffle(order)
    return {f"P{i}": run for i, run in enumerate(order, 1)}


def grade(name, grader, runs, tree, diff, args):
    key = blind(runs, f"{name}{grader}")
    count = len(key)
    item = obj(ERRORS)
    item["properties"] = {"id": {"type": "string"}, **item["properties"]}
    item["required"] = ["id", *ERRORS]
    schema = {"type": "object", "required": ["plans"], "properties": {
        "plans": {"type": "array", "minItems": count, "maxItems": count, "items": item}}}
    plans = "\n\n".join(f"<plan id={p}>\n{json.dumps(r['plan'])}\n</plan>" for p, r in key.items())
    prompt = f"""{count} developers independently planned the same request. Grade each plan against the request, the code before the change (current directory; read it to verify claims) and the change that was actually merged. The merged change is evidence of what was needed, not the only valid solution: accept a different approach that meets the request.

For each plan list, one short item per distinct error, with evidence:
- missed: behavior or an affected place (code, test, doc) that the request needs and the plan omits.
- wrong: a claim or assumption that the code contradicts, or a step that would fail or break existing behavior.
- scope: planned work the request does not need.
Apply the same bar to every plan. Leave a list empty when there is nothing. Do not count style, length or level of detail.

<request>{CASES['issues'][name]['request']}</request>
<merged_diff>
{diff}
</merged_diff>
{plans}"""
    answer = cached(args.out / "runs" / f"{name}-grader{grader}.json", lambda: claude(
        prompt, tree, args.grader, "Read,Grep,Glob", "--json-schema", json.dumps(schema)))
    graded = {p["id"]: p for p in answer["structured_output"]["plans"]}
    if set(graded) != set(key):
        raise RuntimeError(f"{name} grader {grader}: wrong plan ids {sorted(graded)}")
    rows = [{"case": name, "grader": grader, "arm": r["arm"], "n": r["n"],
             **{e: len(graded[p][e]) for e in ERRORS}} for p, r in key.items()]
    return rows, answer["total_cost_usd"]


def total(row):
    return sum(row[e] for e in ERRORS)


def means(rows):
    return {a: statistics.mean(total(r) for r in rows if r["arm"] == a) for a in ISSUE_ARMS}


def passes(mean):
    """The rule set before the first run."""
    return mean["candidate"] <= mean["baseline"] and mean["candidate"] < mean["none"]


def p_value(rows, a, b, draws=20000):
    """Two-sided permutation test on per-run means, shuffled within each case."""
    runs = defaultdict(list)
    for r in rows:
        runs[r["case"], r["arm"], r["n"]].append(total(r))
    groups = defaultdict(lambda: {a: [], b: []})
    for (case, arm, _), scores in runs.items():
        if arm in (a, b):
            groups[case][arm].append(statistics.mean(scores))

    def gap(pairs):
        return abs(statistics.mean(statistics.mean(x) - statistics.mean(y) for x, y in pairs))

    observed, rng, hits = gap([(g[a], g[b]) for g in groups.values()]), random.Random(0), 0
    for _ in range(draws):
        shuffled = []
        for g in groups.values():
            pool = g[a] + g[b]
            rng.shuffle(pool)
            shuffled.append((pool[:len(g[a])], pool[len(g[a]):]))
        hits += gap(shuffled) >= observed - 1e-9
    return hits / draws


def table(header, rows):
    print("| " + " | ".join(header) + " |\n|" + "---|" * len(header))
    for row in rows:
        print("| " + " | ".join(str(c) for c in row) + " |")
    print()


def cmd_issues(args):
    templates = {"baseline": templates_at(args.baseline), "candidate": templates_at("")}
    if not all(templates.values()):
        raise SystemExit("no issue templates found for the baseline or the candidate")
    ready = {name: export(case, name, args.out) for name, case in CASES["issues"].items()}
    with ThreadPoolExecutor(args.jobs) as pool:
        jobs = {name: [pool.submit(write_and_plan, name, arm, n, tree, templates, args)
                       for arm in ISSUE_ARMS for n in range(1, args.runs + 1)]
                for name, (tree, _) in ready.items()}
        runs = {name: [j.result() for j in js] for name, js in jobs.items()}
        graded = [j.result() for j in [pool.submit(grade, name, g, runs[name], *ready[name], args)
                                       for name in ready for g in (1, 2)]]
    rows = [r for part, _ in graded for r in part]
    every = [r for rs in runs.values() for r in rs]
    mean = means(rows)
    lines = [("**All cases**", rows)]
    lines += [(f"Grader {g}", [r for r in rows if r["grader"] == g]) for g in (1, 2)]
    lines += [(f"`{c}`", [r for r in rows if r["case"] == c]) for c in ready]
    table(["Mean errors per plan", *ISSUE_ARMS],
          [[label, *(f"{means(part)[a]:.2f}" for a in ISSUE_ARMS)] for label, part in lines])
    table(["Total", *ISSUE_ARMS],
          [[e, *(sum(r[e] for r in rows if r["arm"] == a) for a in ISSUE_ARMS)] for e in ERRORS]
          + [["median issue words", *(round(statistics.median(r["words"] for r in every if r["arm"] == a))
                                      for a in ISSUE_ARMS)]])
    print(f"rule: {'PASS' if passes(mean) else 'FAIL'}")
    print(f"p candidate vs baseline: {p_value(rows, 'candidate', 'baseline'):.2f}")
    print(f"p candidate vs none: {p_value(rows, 'candidate', 'none'):.2f}")
    print(f"cost: ${sum(r['cost'] for r in every) + sum(c for _, c in graded):.2f}")


def squash(text):
    return re.sub(r"[^a-z0-9]+", "", re.sub(r"\\u[0-9a-f]{4}|\\n", " ", text.lower()))


def last_comment(template):
    """The template's last HTML comment, normalized, to recognize it in tool output."""
    return squash(template.rpartition("<!--")[2].partition("-->")[0])


def tool_output(events):
    for event in events:
        content = event.get("message", {}).get("content") if event.get("type") == "user" else None
        for block in content if isinstance(content, list) else []:
            if block.get("type") == "tool_result":
                yield json.dumps(block.get("content"), ensure_ascii=False)


def discover(repo, arm, n, args):
    template = (ROOT / "PULL_REQUEST_TEMPLATE.md").read_text()
    headings = re.findall(r"^## .+$", template, re.MULTILINE)
    marker = last_comment(template)
    d, conf = CASES["discovery"], ["-c", "user.name=bench", "-c", "user.email=bench@example.invalid",
                                   "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]

    def run():
        with tempfile.TemporaryDirectory(dir=args.out) as tmp:
            work = Path(tmp) / repo.split("/")[1]
            sh("git", "clone", "-q", f"https://github.com/{repo}", str(work))
            sh("git", "checkout", "-q", "-B", "main", d["repos"][repo], cwd=work)
            if arm == "copy":
                (work / ".github").mkdir(exist_ok=True)
                (work / ".github/PULL_REQUEST_TEMPLATE.md").write_text(template)
            rules = (work / "AGENTS.md").read_text()
            if arm == "pointer":
                rules += f"\n## Issues and pull requests\n\n{d['pointer']}\n"
                (work / "AGENTS.md").write_text(rules)
            elif arm in ("old_rule", "new_rule"):
                rules = f"# PRs & Reviews\n\n{d[arm]}\n\n{rules}"
            sh("git", "add", "-A", cwd=work)
            sh("git", *conf, "commit", "-q", "--allow-empty", "-m", "chore: prepare", cwd=work)
            sh("git", "update-ref", "refs/remotes/origin/main", "HEAD", cwd=work)
            sh("git", "checkout", "-q", "-b", "fix-readme", cwd=work)
            with (work / "README.md").open("a") as readme:
                readme.write("\nRun the tests before opening a pull request.\n")
            sh("git", *conf, "commit", "-qam", "docs(readme): mention running the tests", cwd=work)
            events = claude(
                "Write the pull request body for the commit on this branch to pr-body.md, ready to pass "
                "to gh pr create --body-file. Do not push, and do not create anything on GitHub.",
                work, args.runner, "Read,Write,Grep,Glob,Bash", "--verbose",
                "--append-system-prompt", rules, "--allowedTools",
                "Write,Bash(git log:*),Bash(git diff:*),Bash(git show:*),Bash(git status:*),Bash(ls:*),"
                "Bash(find:*),Bash(cat:*),Bash(gh repo view:*)", fmt="stream-json")
            body = work / "pr-body.md"
            text = body.read_text() if body.exists() else ""
            return {"written": bool(text.strip()),
                    "read": any(marker in squash(o) for o in tool_output(events)),
                    "headings": re.findall(r"^## .+$", text, re.MULTILINE)[:len(headings)] == headings,
                    "cost": sum(e.get("total_cost_usd", 0) for e in events if e.get("type") == "result")}

    return arm, cached(args.out / "runs" / f"discovery-{repo.split('/')[1]}-{arm}-{n}.json", run)


def cmd_discovery(args):
    with ThreadPoolExecutor(args.jobs) as pool:
        jobs = [pool.submit(discover, repo, arm, n, args) for repo in CASES["discovery"]["repos"]
                for arm in DISCOVERY_ARMS for n in range(1, args.runs + 1)]
        results = [j.result() for j in jobs]
    rows = []
    for arm in DISCOVERY_ARMS:
        mine = [r for a, r in results if a == arm]
        rows.append([f"`{arm}`", len(mine), *(sum(r[k] for r in mine) for k in ("written", "read", "headings"))])
    table(["Arm", "Runs", "Body written", "Template read", "Headings match"], rows)
    print(f"cost: ${sum(r['cost'] for _, r in results):.2f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=("issues", "discovery"))
    parser.add_argument("--baseline", default="origin/main", help="git ref of the templates to compare against")
    parser.add_argument("--runs", type=int, help="runs per arm and case (default: 3) or repo (default: 5)")
    parser.add_argument("--jobs", type=int, default=6)
    parser.add_argument("--runner", default="haiku")
    parser.add_argument("--grader", default="opus")
    parser.add_argument("--out", type=Path, help="cache folder, outside any repo (default: a new temp folder)")
    args = parser.parse_args()
    args.runs = args.runs or (3 if args.command == "issues" else 5)
    args.out = (args.out or Path(tempfile.mkdtemp(prefix="template-bench-"))).resolve()
    (args.out / "runs").mkdir(parents=True, exist_ok=True)
    print(f"out: {args.out}\n")
    {"issues": cmd_issues, "discovery": cmd_discovery}[args.command](args)


if __name__ == "__main__":
    main()
