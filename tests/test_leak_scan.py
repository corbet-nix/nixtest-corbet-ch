# SPDX-License-Identifier: MIT OR Apache-2.0
"""Tests for tools/leak-scan. Every value in here is invented: documentation
addresses, a made-up host and a made-up person."""

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "..", "tools", "leak-scan")

loader = importlib.machinery.SourceFileLoader("leak_scan", TOOL)
spec = importlib.util.spec_from_loader("leak_scan", loader)
leak = importlib.util.module_from_spec(spec)
sys.modules["leak_scan"] = leak
loader.exec_module(leak)

PATTERNS = r"""
# invented values only
host     \bbox-alpha\b
host     \bbox-beta\b
address  \b203\.0\.113\.\d+\b
person   \bAlice\b
path     /home/alice
@ignore-path vendor/*
@allow-line person (?i)copyright|spdx|author
"""


def run(argv, cwd=None):
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        previous = os.getcwd()
        if cwd:
            os.chdir(cwd)
        try:
            status = leak.main(argv)
        finally:
            os.chdir(previous)
    return status, out.getvalue(), err.getvalue()


class Fixture(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = self._tmp.name
        self.patterns = self.write("patterns.txt", PATTERNS)
        self.tree = os.path.join(self.tmp, "tree")
        os.makedirs(self.tree)

    def write(self, rel, text, base=None):
        path = os.path.join(base or self.tmp, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)
        return path

    def put(self, rel, text):
        return self.write(rel, text, self.tree)

    def scan(self, *extra):
        return run(["--patterns", self.patterns, *extra, self.tree])


class PatternFile(Fixture):
    def test_empty_pattern_file_is_refused(self):
        bad = self.write("empty.txt", "# nothing\n")
        status, _, err = run(["--patterns", bad, self.tree])
        self.assertEqual(status, 2)
        self.assertIn("no patterns", err)

    def test_missing_pattern_file_is_refused(self):
        status, _, err = run([self.tree])
        self.assertEqual(status, 2)
        self.assertIn("no pattern file", err)

    def test_environment_supplies_the_pattern_file(self):
        self.put("a.txt", "see bax-alpha\nbox-alpha here\n")
        os.environ["LEAK_PATTERNS_FILE"] = self.patterns
        self.addCleanup(os.environ.pop, "LEAK_PATTERNS_FILE")
        status, out, _ = run([self.tree])
        self.assertEqual(status, 1)
        self.assertIn("a.txt:2: host:", out)

    def test_bad_regex_and_empty_match_are_refused(self):
        for text in ("host (unclosed\n", "host x*\n", "Host abc\n", "host\n", "@what x\n"):
            bad = self.write("bad.txt", text)
            status, _, err = run(["--patterns", bad, self.tree])
            self.assertEqual(status, 2, text)
            self.assertIn("bad.txt:1", err)


class DirectoryScan(Fixture):
    def test_clean_tree_exits_zero(self):
        self.put("a.txt", "192.0.2.7 is fine\nexample.org\n")
        status, out, err = self.scan()
        self.assertEqual((status, out), (0, ""))
        self.assertIn("clean", err)

    def test_hit_reports_file_line_kind_and_masks_the_value(self):
        self.put("sub/a.txt", "ok\nconnect to box-alpha on 203.0.113.9\n")
        status, out, _ = self.scan()
        self.assertEqual(status, 1)
        lines = out.strip().split("\n")
        self.assertEqual(
            lines,
            [
                "sub/a.txt:2: address: connect to *** on ***",
                "sub/a.txt:2: host: connect to *** on ***",
            ],
        )
        self.assertNotIn("box-alpha", out)
        self.assertNotIn("203.0.113", out)

    def test_reveal_prints_the_value(self):
        self.put("a.txt", "box-alpha\n")
        _, out, _ = self.scan("--reveal")
        self.assertIn("box-alpha", out)

    def test_path_name_is_scanned_and_reported_at_line_zero(self):
        self.put("box-beta.nix", "clean content\n")
        status, out, _ = self.scan()
        self.assertEqual(status, 1)
        self.assertEqual(out.strip(), "***.nix:0: host: ***.nix")

    def test_output_is_sorted_and_deterministic(self):
        self.put("z.txt", "box-alpha\n")
        self.put("a.txt", "x\nbox-beta\nbox-alpha\n")
        first = self.scan()
        second = self.scan()
        self.assertEqual(first, second)
        order = [line.split(": ")[0] for line in first[1].strip().split("\n")]
        self.assertEqual(order, ["a.txt:2", "a.txt:3", "z.txt:1"])

    def test_binary_file_is_skipped(self):
        path = os.path.join(self.tree, "blob.bin")
        with open(path, "wb") as handle:
            handle.write(b"\0\1\2 box-alpha \0")
        self.assertEqual(self.scan()[0], 0)

    def test_dot_git_is_skipped(self):
        self.put(".git/config", "box-alpha\n")
        self.assertEqual(self.scan()[0], 0)

    def test_symlink_target_is_scanned(self):
        os.symlink("/home/alice/secret", os.path.join(self.tree, "link"))
        status, out, _ = self.scan()
        self.assertEqual(status, 1)
        self.assertIn("link:1: path:", out)

    def test_ignore_path_from_the_pattern_file_and_exclude_option(self):
        self.put("vendor/x.txt", "box-alpha\n")
        self.put("docs/y.txt", "box-alpha\n")
        status, out, _ = self.scan()
        self.assertEqual(out.strip().split(":")[0], "docs/y.txt")
        self.assertEqual(self.scan("--exclude", "docs")[0], 0)

    def test_allow_line_exempts_only_its_kind(self):
        self.put("LICENSE", "Copyright 2026 Alice\n")
        self.put("n.md", "Alice decided this\nCopyright Alice, box-alpha\n")
        status, out, _ = self.scan()
        self.assertEqual(status, 1)
        self.assertNotIn("LICENSE", out)
        self.assertIn("n.md:1: person:", out)
        self.assertNotIn("n.md:2: person", out)
        self.assertIn("n.md:2: host:", out)

    def test_json_format(self):
        self.put("a.txt", "box-alpha\n")
        status, out, _ = self.scan("--format", "json")
        data = json.loads(out)
        self.assertEqual(status, 1)
        self.assertEqual(data["scanned"], 1)
        self.assertEqual(
            data["findings"],
            [{"path": "a.txt", "line": 1, "kind": "host", "excerpt": "***"}],
        )

    def test_long_line_is_trimmed_around_the_hit(self):
        self.put("a.txt", "x" * 400 + " box-alpha " + "y" * 400 + "\n")
        _, out, _ = self.scan()
        excerpt = out.strip().split(": ", 2)[2]
        self.assertIn("***", excerpt)
        self.assertLessEqual(len(excerpt), leak.EXCERPT_WIDTH + 2)


class AllowList(Fixture):
    def test_entry_with_a_reason_suppresses_matching_kind_and_path(self):
        self.put("docs/a.md", "box-alpha\n203.0.113.4\n")
        self.put(".leak-allow", "docs/*.md host the document explains the scheme with a sample name\n")
        status, out, _ = self.scan()
        self.assertEqual(status, 1)
        self.assertNotIn("host", out)
        self.assertIn("docs/a.md:2: address:", out)

    def test_star_kind_suppresses_every_kind(self):
        self.put("docs/a.md", "box-alpha 203.0.113.4\n")
        self.put(".leak-allow", "docs/a.md * the whole file is a captured fixture\n")
        self.assertEqual(self.scan()[0], 0)

    def test_entry_without_reason_is_a_configuration_error(self):
        self.put(".leak-allow", "docs/a.md host\n")
        status, _, err = self.scan()
        self.assertEqual(status, 2)
        self.assertIn(".leak-allow:1", err)

    def test_too_short_reason_is_refused(self):
        self.put(".leak-allow", "docs/a.md host ok\n")
        self.assertEqual(self.scan()[0], 2)

    def test_stale_entry_is_a_finding(self):
        self.put("a.txt", "clean\n")
        self.put(".leak-allow", "# header\nold/*.md host this file was removed long ago\n")
        status, out, _ = self.scan()
        self.assertEqual(status, 1)
        self.assertIn(".leak-allow:2: stale-allow:", out)

    def test_entry_for_a_kind_without_pattern_is_not_stale(self):
        self.put("a.txt", "clean\n")
        self.put(".leak-allow", "a.txt serial a serial pattern may exist elsewhere\n")
        self.assertEqual(self.scan()[0], 0)

    def test_explicit_allow_file_and_no_allow(self):
        self.put("a.txt", "box-alpha\n")
        other = self.write("elsewhere.allow", "a.txt host sample name used in the walkthrough\n")
        self.assertEqual(self.scan("--allow", other)[0], 0)
        self.put(".leak-allow", "a.txt host sample name used in the walkthrough\n")
        self.assertEqual(self.scan("--no-allow")[0], 1)


def git(repo, *args, env=None):
    base = {
        "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@example.org",
        "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@example.org",
        "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_SYSTEM": os.devnull,
        "PATH": os.environ["PATH"], "HOME": repo,
    }
    base.update(env or {})
    subprocess.run(["git", "-C", repo, *args], check=True, env=base, stdout=subprocess.PIPE)


class GitModes(Fixture):
    def setUp(self):
        super().setUp()
        self.repo = os.path.join(self.tmp, "repo")
        os.makedirs(self.repo)
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "config", "commit.gpgsign", "false")

    def commit(self, message):
        git(self.repo, "add", "-A")
        git(self.repo, "commit", "-q", "-m", message)

    def test_git_mode_reads_the_revision_not_the_working_tree(self):
        self.write("a.txt", "box-alpha\n", self.repo)
        self.commit("first")
        self.write("a.txt", "clean now\n", self.repo)  # uncommitted fix
        status, out, _ = run(["--patterns", self.patterns, "--git", self.repo, "--rev", "HEAD"])
        self.assertEqual(status, 1)
        self.assertIn("a.txt:1: host:", out)

    def test_git_mode_reads_the_allow_list_of_the_revision(self):
        self.write("a.txt", "box-alpha\n", self.repo)
        self.write(".leak-allow", "a.txt host sample name used in the walkthrough\n", self.repo)
        self.commit("first")
        self.assertEqual(run(["--patterns", self.patterns, "--git", self.repo])[0], 0)

    def test_history_finds_a_value_that_was_removed_again(self):
        self.write("a.txt", "fine\n", self.repo)
        self.commit("start")
        self.write("a.txt", "fine\nline two box-alpha\n", self.repo)
        self.commit("add a host named box-beta")
        self.write("a.txt", "fine\n", self.repo)
        self.commit("remove it")
        status, out, _ = run(["--patterns", self.patterns, "--history", self.repo, "--format", "json"])
        data = json.loads(out)
        self.assertEqual(status, 1)
        self.assertEqual(data["commits"], 3)
        self.assertEqual(data["commits_with_hits"], 1)
        host = data["kinds"]["host"]
        self.assertEqual(host["commits"], 1)
        self.assertEqual(host["lines"], 2)  # the added line and the message
        self.assertEqual(host["first"]["commit"], host["last"]["commit"])
        example = host["examples"][0]
        self.assertNotIn("box-", json.dumps(data))
        self.assertEqual({e["path"] for e in host["examples"]}, {"<message>", "a.txt"})
        self.assertEqual(example["line"] in (1, 2), True)
        # the working tree at HEAD is clean even though history is not
        self.assertEqual(run(["--patterns", self.patterns, "--git", self.repo])[0], 0)

    def test_history_reports_line_number_of_the_added_line(self):
        self.write("a.txt", "one\ntwo\n", self.repo)
        self.commit("start")
        self.write("a.txt", "one\ntwo\nthree\nbox-alpha\n", self.repo)
        self.commit("more")
        _, out, _ = run(["--patterns", self.patterns, "--history", self.repo, "--format", "json"])
        example = json.loads(out)["kinds"]["host"]["examples"][0]
        self.assertEqual((example["path"], example["line"]), ("a.txt", 4))

    def test_history_first_and_last(self):
        for index, text in enumerate(["box-alpha\n", "x\n", "box-beta\n"]):
            self.write("f%d.txt" % index, text, self.repo)
            self.commit("c%d" % index)
        _, out, _ = run(["--patterns", self.patterns, "--history", self.repo, "--format", "json"])
        host = json.loads(out)["kinds"]["host"]
        self.assertEqual(host["commits"], 2)
        self.assertNotEqual(host["first"]["commit"], host["last"]["commit"])

    def test_clean_history_exits_zero(self):
        self.write("a.txt", "fine\n", self.repo)
        self.commit("start")
        self.assertEqual(run(["--patterns", self.patterns, "--history", self.repo])[0], 0)

    def test_sweep_covers_every_repository_under_a_parent(self):
        self.write("a.txt", "box-alpha\n", self.repo)
        self.commit("first")
        git(self.repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        parent = os.path.dirname(self.repo)
        status, out, _ = run(["--patterns", self.patterns, "--sweep", parent])
        self.assertEqual(status, 1)
        self.assertEqual(out.strip(), "repo: 1 findings  host 1")
        status, out, _ = run(["--patterns", self.patterns, "--sweep", parent, "--history"])
        self.assertEqual(status, 1)
        self.assertIn("repo: 1/1 commits  host 1c/1l", out)

    def test_sweep_reports_a_repository_without_the_revision(self):
        self.write("a.txt", "fine\n", self.repo)
        self.commit("first")
        status, out, _ = run(["--patterns", self.patterns, "--sweep", os.path.dirname(self.repo)])
        self.assertEqual(status, 2)
        self.assertIn("repo: no origin/main", out)


if __name__ == "__main__":
    unittest.main()
