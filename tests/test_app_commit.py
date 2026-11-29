"""Tests for scripts/app-commit.py against a throwaway git repo and a stub GraphQL server."""

import base64
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "app-commit.py"
HEAD_A = "a" * 40
HEAD_B = "b" * 40


def head_reply(oid):
    return {
        "data": {
            "viewer": {"login": "test-app[bot]"},
            "repository": {"ref": {"target": {"oid": oid}}},
        }
    }


def commit_reply():
    return {"data": {"createCommitOnBranch": {"commit": {"oid": "c" * 40, "url": "https://example.test/c"}}}}


def stale_reply():
    return {"errors": [{"type": "STALE_DATA", "message": "Head ref moved"}]}


class StubHandler(BaseHTTPRequestHandler):
    """Serves canned (status, reply) pairs from the class attribute `state` and records requests."""

    state = None

    def do_POST(self):
        state = self.state
        state["requests"].append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        status, reply = state["responses"].pop(0)
        body = json.dumps(reply).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class RepoStubTestCase(unittest.TestCase):
    """A git repo with one committed file and a local stub GitHub API at GITHUB_API_URL."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.repo = Path(self.tmp.name) / "repo"
        self.repo.mkdir()
        self.state = {"requests": [], "responses": []}
        StubHandler.state = self.state
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), StubHandler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.env = {
            **os.environ,
            "GH_TOKEN": "test-token",
            "GITHUB_API_URL": f"http://127.0.0.1:{self.server.server_port}",
            "GIT_CONFIG_GLOBAL": os.devnull,
        }
        self.git("init", "-q", "-b", "main")
        self.write("data.json", "original\n")
        self.git("add", "data.json")
        self.git("-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "commit", "-qm", "init")

    def git(self, *args):
        subprocess.run(["git", *args], cwd=self.repo, env=self.env, check=True, capture_output=True)

    def write(self, path, content):
        (self.repo / path).write_text(content)

    def run_script(self, paths="data.json", message="chore: update"):
        command = [sys.executable, str(SCRIPT), "--paths", paths, "--message", message, "--ref", "main", "--repo", "owner/name"]
        return subprocess.run(command, check=False, cwd=self.repo, env=self.env, capture_output=True, text=True)

    def mutations(self):
        return [r for r in self.state["requests"] if r["query"].strip().startswith("mutation")]

    def commit_input(self, index=0):
        return self.mutations()[index]["variables"]["input"]


class NoOpTest(RepoStubTestCase):
    def test_unchanged_paths_exit_zero_without_request(self):
        result = self.run_script()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.state["requests"], [])


class AdditionsTest(RepoStubTestCase):
    def test_modified_file_sends_base64_addition_with_stub_head_oid(self):
        self.write("data.json", "updated\n")
        self.state["responses"] = [(200, head_reply(HEAD_A)), (200, commit_reply())]

        result = self.run_script(message="chore: refresh")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.mutations()), 1)
        commit_input = self.commit_input()
        self.assertEqual(commit_input["expectedHeadOid"], HEAD_A)
        self.assertEqual(commit_input["message"]["headline"], "chore: refresh")
        self.assertIn("Signed-off-by: test-app[bot]", commit_input["message"]["body"])
        contents = base64.b64encode(b"updated\n").decode()
        self.assertEqual(
            commit_input["fileChanges"],
            {"additions": [{"path": "data.json", "contents": contents}], "deletions": []},
        )


class DeletionsTest(RepoStubTestCase):
    def test_deleted_file_is_sent_as_deletion(self):
        (self.repo / "data.json").unlink()
        self.state["responses"] = [(200, head_reply(HEAD_A)), (200, commit_reply())]

        result = self.run_script()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.commit_input()["fileChanges"], {"additions": [], "deletions": [{"path": "data.json"}]})


class GraphqlErrorsTest(RepoStubTestCase):
    def test_errors_in_response_exit_non_zero_with_error_text_on_stderr(self):
        self.write("data.json", "updated\n")
        self.state["responses"] = [(200, head_reply(HEAD_A)), (200, {"errors": [{"message": "boom"}]})]

        result = self.run_script()

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("boom", result.stderr)
        self.assertNotIn("test-token", result.stderr)


class StaleDataTest(RepoStubTestCase):
    def test_first_stale_rereads_head_and_retries_once(self):
        self.write("data.json", "updated\n")
        self.state["responses"] = [(200, head_reply(HEAD_A)), (200, stale_reply()), (200, head_reply(HEAD_B)), (200, commit_reply())]

        result = self.run_script()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([self.commit_input(i)["expectedHeadOid"] for i in range(2)], [HEAD_A, HEAD_B])

    def test_second_stale_exits_non_zero(self):
        self.write("data.json", "updated\n")
        self.state["responses"] = [(200, head_reply(HEAD_A)), (200, stale_reply()), (200, head_reply(HEAD_B)), (200, stale_reply())]

        result = self.run_script()

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.mutations()), 2)
        self.assertIn("STALE_DATA", result.stderr)


if __name__ == "__main__":
    unittest.main()
