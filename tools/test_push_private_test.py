# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Regression tests for tools/push_private_test.py, on throwaway repositories (no network)."""
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import push_private_test as ppt  # noqa: E402


def sh(repo, *args):
    return subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True, check=True).stdout


def make_repo():
    repo = Path(tempfile.mkdtemp(prefix="ppt-"))
    sh(repo, "init", "-q")
    sh(repo, "config", "user.email", "test@example.invalid")
    sh(repo, "config", "user.name", "test")
    sh(repo, "config", "core.autocrlf", "false")
    (repo / ".gitignore").write_text("/Debug/Research/\n*.log\n")
    (repo / "a.lua").write_text("one\n")
    sh(repo, "add", "-A")
    sh(repo, "commit", "-q", "-m", "base")
    return repo


def files(repo, commit):
    return set(sh(repo, "ls-tree", "-r", "--name-only", commit).split())


def test_snapshot_includes_research_and_leaves_checkout_alone():
    repo = make_repo()
    try:
        (repo / "a.lua").write_text("two\n")                  # uncommitted change
        (repo / "new.lua").write_text("new\n")                # untracked, not ignored
        (repo / "noise.log").write_text("x\n")                # ignored, stays out
        (repo / "Debug" / "Research").mkdir(parents=True)
        (repo / "Debug" / "Research" / "Signals.lua").write_text("research\n")
        sh(repo, "add", "new.lua")                             # something staged in the real index
        status_before, index_before = sh(repo, "status", "--porcelain"), sh(repo, "diff", "--cached")
        head = sh(repo, "rev-parse", "HEAD").strip()

        commit, _ = ppt.build_snapshot(repo, None, "snap")
        assert commit
        assert files(repo, commit) == {".gitignore", "a.lua", "new.lua", "Debug/Research/Signals.lua"}
        assert sh(repo, "show", f"{commit}:a.lua") == "two\n", "uncommitted changes are in the snapshot"
        assert sh(repo, "rev-parse", f"{commit}^").strip() == head, "the first snapshot sits on HEAD"
        assert sh(repo, "status", "--porcelain") == status_before, "the working tree is untouched"
        assert sh(repo, "diff", "--cached") == index_before, "the real index is untouched"
        assert sh(repo, "rev-parse", "HEAD").strip() == head
        assert sh(repo, "check-ignore", "Debug/Research/Signals.lua").strip(), "Research stays ignored"

        again, _ = ppt.build_snapshot(repo, commit, "snap")
        assert again is None, "an identical snapshot is not rebuilt"
        (repo / "Debug" / "Research" / "BuildStamp.lua").write_text("stamp 1\n")
        stamped, _ = ppt.build_snapshot(repo, commit, "snap")
        assert stamped is None, "a deploy's build stamp alone is not a new snapshot"

        (repo / "Debug" / "Research" / "Signals.lua").write_text("research 2\n")
        second, _ = ppt.build_snapshot(repo, commit, "snap 2")
        parents = sh(repo, "rev-list", "--parents", "-n", "1", second).split()[1:]
        assert parents == [commit], "HEAD already in the history adds no second parent"

        sh(repo, "commit", "-q", "-m", "more")                 # HEAD moves on
        (repo / "a.lua").write_text("three\n")
        third, _ = ppt.build_snapshot(repo, second, "snap 3")
        parents = sh(repo, "rev-list", "--parents", "-n", "1", third).split()[1:]
        assert parents == [second, sh(repo, "rev-parse", "HEAD").strip()], \
            "a new HEAD joins as a second parent, so the push stays a fast-forward"
    finally:
        shutil.rmtree(repo, ignore_errors=True)


def test_remote_guards():
    repo = make_repo()
    try:
        assert "no 'private' remote" in ppt.remote_problem(repo, "private")
        sh(repo, "remote", "add", "origin", "https://github.com/someone/Thing.git")
        sh(repo, "remote", "add", "private", "git@github.com:someone/Thing")
        assert "same repository as origin" in ppt.remote_problem(repo, "private")
        sh(repo, "remote", "set-url", "private", "https://example.invalid/thing.git")
        assert "not a GitHub repository" in ppt.remote_problem(repo, "private")
        # A push goes to the push URL, so that is checked too: here the fetch URL is another
        # (private) repository while the push URL leads to origin.
        sh(repo, "remote", "set-url", "private", "https://github.com/someone/Other")
        sh(repo, "remote", "set-url", "--push", "private", "https://github.com/someone/Thing")
        real_run = ppt.subprocess.run

        def run(cmd, *args, **kwargs):
            if cmd and cmd[0] == "gh":
                return subprocess.CompletedProcess(cmd, 0, "PRIVATE\n", "")
            return real_run(cmd, *args, **kwargs)
        ppt.subprocess.run = run
        try:
            assert "same repository as origin" in (ppt.remote_problem(repo, "private") or ""), \
                "a push URL that leads to origin is refused"
            sh(repo, "remote", "set-url", "--push", "private", "https://github.com/someone/Other")
            assert ppt.remote_problem(repo, "private") is None, "a private remote passes"
        finally:
            ppt.subprocess.run = real_run
    finally:
        shutil.rmtree(repo, ignore_errors=True)


def test_test_build_versions():
    toc = "## Title: JustAC\r\n## Version: 6.7.0\r\n## License: GPL\r\n"
    assert ppt.toc_version(toc) == "6.7.0", "CRLF TOCs read too"
    stamped = ppt.with_version(toc, "6.7.0-test.3")
    assert stamped == "## Title: JustAC\r\n## Version: 6.7.0-test.3\r\n## License: GPL\r\n", stamped
    try:
        ppt.toc_version("## Version: 1\n## Version: 2\n")
        raise AssertionError("two Version fields are refused")
    except RuntimeError:
        pass
    tags = ["test-6.7.0.1", "test-6.7.0.4", "test-6.6.0.9", "v6.7.0", "test-6.7.0.x", "test-6.7.01.5"]
    assert ppt.next_build_number(tags, "6.7.0") == 5, "numbers count per base version"
    assert ppt.next_build_number(tags, "6.8.0") == 1
    listed = {"test-6.7.0.1": "aaa", "v6.7.0": "bbb"}
    assert ppt.next_build_number(listed, "6.7.0") == 2, "the tag listing is a {tag: commit} map"
    assert ppt.has_test_build(listed, "aaa"), "a snapshot with a test tag has its build"
    assert not ppt.has_test_build(listed, "bbb"), "a release tag is not a test build"
    assert not ppt.has_test_build(listed, "ccc"), "an untagged snapshot still needs its build"


def main():
    for test in (test_snapshot_includes_research_and_leaves_checkout_alone, test_remote_guards,
                 test_test_build_versions):
        test()
    print("push private test: snapshot contents, untouched checkout, no-op on identical trees,"
          " fast-forward parents, remote guards and test build versions passed")


if __name__ == "__main__":
    main()
