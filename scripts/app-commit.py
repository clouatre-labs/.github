#!/usr/bin/env python3
"""Commit working-tree changes to a branch via the GraphQL createCommitOnBranch mutation.

Stdlib only. Reads GH_TOKEN (and optional GITHUB_API_URL) from the environment and never
prints the token. Exits 0 without an API call when nothing changed under --paths.
"""

import argparse
import base64
import json
import os
import subprocess
import sys
import urllib.error
import urllib.request

HEAD_QUERY = """
query($owner: String!, $name: String!, $qualifiedName: String!) {
  viewer { login }
  repository(owner: $owner, name: $name) {
    ref(qualifiedName: $qualifiedName) { target { ... on Commit { oid } } }
  }
}
"""
COMMIT_MUTATION = """
mutation($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) { commit { oid url } }
}
"""


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True).stdout


def request(token, url, payload):
    """POST a JSON payload and return the decoded response; exit non-zero on transport errors."""
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "Content-Type": "application/json",
    }
    data = json.dumps(payload).encode()
    try:
        with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=headers)) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"GitHub API request failed: HTTP {error.code} {error.read().decode(errors='replace')}")
    except (urllib.error.URLError, ValueError) as error:
        sys.exit(f"GitHub API request failed: {error}")


def changed_files(paths):
    """Return (additions, deletions) among paths changed against HEAD, both staged and unstaged."""
    if not git("status", "--porcelain", "--", *paths):
        return [], []
    additions, deletions, unmerged = [], [], []
    fields = git("status", "--porcelain", "-z", "--", *paths).decode().split("\0")
    index = 0
    while index < len(fields):
        entry = fields[index]
        index += 1
        if not entry:
            continue
        status, path = entry[:2], entry[3:]
        if "R" in status or "C" in status:
            index += 1  # skip the original path that follows a rename or copy entry
        if "U" in status:
            unmerged.append(path)
        elif "D" in status:
            deletions.append(path)
        else:
            additions.append(path)
    if unmerged:
        sys.exit(f"Unresolved merge conflicts, refusing to commit: {unmerged}")
    return sorted(additions), sorted(deletions)


def encode(path):
    try:
        with open(path, "rb") as handle:
            return base64.b64encode(handle.read()).decode("ascii")
    except OSError as error:
        sys.exit(f"Cannot read {path}: {error}")


def head(token, api, repo, ref):
    """Return (head oid of ref, login of the token's identity), read fresh on every call."""
    owner, _, name = repo.partition("/")
    if not owner or not name:
        sys.exit(f"--repo must be owner/name, got {repo!r}")
    qualified = ref if ref.startswith("refs/") else f"refs/heads/{ref}"
    variables = {"owner": owner, "name": name, "qualifiedName": qualified}
    result = request(token, f"{api}/graphql", {"query": HEAD_QUERY, "variables": variables})
    errors = result.get("errors") or []
    data = result.get("data") or {}
    target = ((data.get("repository") or {}).get("ref") or {}).get("target") or {}
    if errors or not target.get("oid"):
        detail = errors or [f"ref {qualified} not found in {repo}"]
        sys.exit(f"Reading head of {qualified} failed: {json.dumps(detail)}")
    return target["oid"], data["viewer"]["login"]


def is_stale(error):
    return error.get("type") == "STALE_DATA" or "STALE_DATA" in error.get("message", "")


def commit(token, api, repo, ref, message, additions, deletions):
    """Create the commit; retry once when the branch moved between the head read and the write."""
    for attempt in (1, 2):
        oid, login = head(token, api, repo, ref)
        payload = {
            "query": COMMIT_MUTATION,
            "variables": {
                "input": {
                    "branch": {"repositoryNameWithOwner": repo, "branchName": ref},
                    "expectedHeadOid": oid,
                    "message": {
                        "headline": message,
                        "body": f"Signed-off-by: {login} <{login}@users.noreply.github.com>",
                    },
                    "fileChanges": {
                        "additions": [{"path": path, "contents": encode(path)} for path in additions],
                        "deletions": [{"path": path} for path in deletions],
                    },
                }
            },
        }
        print(f"Committing {len(additions)} addition(s) and {len(deletions)} deletion(s) on {oid}")
        errors = request(token, f"{api}/graphql", payload).get("errors") or []
        if not errors:
            return
        if attempt == 1 and any(is_stale(error) for error in errors):
            print("Branch moved since the head was read; retrying once", file=sys.stderr)
            continue
        sys.exit(f"createCommitOnBranch failed: {json.dumps(errors)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--paths", required=True, help="space- or newline-separated repo-relative paths")
    parser.add_argument("--message", required=True, help="commit headline")
    parser.add_argument("--ref", required=True, help="branch name, e.g. main")
    parser.add_argument("--repo", required=True, help="owner/name of the repository")
    args = parser.parse_args()

    token = os.environ.get("GH_TOKEN")
    if not token:
        sys.exit("GH_TOKEN is not set")
    api = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    paths = args.paths.split()
    if not paths:
        sys.exit("--paths must name at least one path")

    os.chdir(git("rev-parse", "--show-toplevel").decode().strip())
    additions, deletions = changed_files(paths)
    if not additions and not deletions:
        print(f"Nothing to commit under {' '.join(paths)}")
        return
    commit(token, api, args.repo, args.ref, args.message, additions, deletions)
    print("Created commit")


if __name__ == "__main__":
    main()
