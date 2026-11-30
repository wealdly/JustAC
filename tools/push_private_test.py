# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Snapshot the checkout, Research companion included, onto the private test branch and push it.

The test branch lives only in a private repository (the `private` remote); the public repo
never receives it or the gitignored Debug/Research companion. The snapshot is the working
tree as it is now: committed and uncommitted changes, new files Git does not ignore, and
Debug/Research. It is built with a temporary index, so the checkout's branch, index and
working tree are untouched, which keeps it safe in a checkout other sessions share.

Each snapshot is a new commit whose parents are the previous test tip and, when not already
included, the current HEAD, so every push is a fast-forward: no force push, history kept.
A snapshot identical to the previous one is not pushed; if that one never got its test build
(the build failed, or --no-package), the next run builds it. The Research build stamp, which
every runtime deploy rewrites, is left out so a deploy alone is not a new snapshot. A checkout
without Debug/Research (a worktree) is refused unless --no-research says that is intended.

Before pushing, the `private` remote must exist and every URL it fetches from or pushes to
must differ from `origin` and (checked with the GitHub CLI) be a private repository. Any doubt
stops the push.

Each pushed snapshot is also a test build with its own version, `<toc version>-test.<N>`, N
counting the test builds of that base version (from the `test-<version>.<N>` tags). The version
is written only into the packaged JustAC.toc; the source TOC and the public release version
never change. The package, `dist/JustAC-<version>-test.<N>.zip`, is built from the pushed
snapshot commit by the project's own build.ps1 and tools/install_research.ps1, so it holds
JustAC and JustAC_Research exactly as a release and a research install would, and it is
attached to a prerelease tagged `test-<version>.<N>` in the private repository. Tags never use
the `v` prefix, which triggers the release workflow.

Run: python tools/push_private_test.py --dry-run   # build and show the snapshot, push nothing
     python tools/push_private_test.py             # push, package and publish the test build
Options: --message TEXT, --remote NAME (default private), --branch NAME (default test),
         --local NAME (default private-test, the local branch that tracks it),
         --no-package (push only), --no-research (allow a snapshot without Debug/Research).
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESEARCH = "Debug/Research"
BUILD_STAMP = RESEARCH + "/BuildStamp.lua"   # rewritten by every deploy; the package writes its own
EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"   # Git's well-known empty tree


def git(repo, *args, env=None, check=True):
    done = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True,
                          env=env, check=False)
    if check and done.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {done.stderr.strip() or done.stdout.strip()}")
    return done.stdout.strip()


def rev(repo, name):
    """Commit id of `name`, or None when it does not exist."""
    out = git(repo, "rev-parse", "--verify", "--quiet", name + "^{commit}", check=False)
    return out or None


def build_snapshot(repo, previous, message):
    """Build the snapshot commit without touching the checkout. Returns (commit, tree), or
    (None, tree) when the tree matches `previous`."""
    handle, index = tempfile.mkstemp(prefix="private-test-", suffix=".index")
    os.close(handle)
    os.unlink(index)   # git creates it; an empty file is not a valid index
    env = dict(os.environ, GIT_INDEX_FILE=index)
    try:
        git(repo, "read-tree", "HEAD", env=env)
        git(repo, "add", "-A", env=env)                     # tracked changes and new unignored files
        if (Path(repo) / RESEARCH).is_dir():
            git(repo, "add", "-f", "--", RESEARCH, env=env)  # the gitignored companion
            git(repo, "rm", "--cached", "--quiet", "--ignore-unmatch", "--", BUILD_STAMP, env=env)
        tree = git(repo, "write-tree", env=env)
    finally:
        if os.path.exists(index):
            os.unlink(index)
    if previous and git(repo, "rev-parse", previous + "^{tree}") == tree:
        return None, tree
    head = rev(repo, "HEAD")
    parents = []
    if previous:
        parents += ["-p", previous]
    if head and (not previous or not is_ancestor(repo, head, previous)):
        parents += ["-p", head]
    commit = git(repo, "commit-tree", tree, *parents, "-m", message)
    return commit, tree


def is_ancestor(repo, ancestor, descendant):
    done = subprocess.run(["git", "-C", str(repo), "merge-base", "--is-ancestor", ancestor, descendant],
                          capture_output=True, check=False)
    return done.returncode == 0


def toc_version(text):
    versions = re.findall(r"^## Version:[ \t]*(\S+)[ \t\r]*$", text, re.M)
    if len(versions) != 1:
        raise RuntimeError("JustAC.toc must contain exactly one Version field")
    return versions[0]


def with_version(text, version):
    """The TOC text with its Version field replaced, line endings kept."""
    return re.sub(r"^(## Version:[ \t]*)\S+", lambda m: m.group(1) + version, text, count=1, flags=re.M)


def next_build_number(tags, base):
    """1 + the highest N among `test-<base>.<N>` tags."""
    numbers = [int(m.group(1)) for tag in tags
               for m in [re.fullmatch(r"test-" + re.escape(base) + r"\.(\d+)", tag)] if m]
    return max(numbers, default=0) + 1


def remote_tags(repo, remote):
    """{tag: commit} on `remote`. A failed listing raises: an empty answer would restart the
    build numbers at 1."""
    out = git(repo, "ls-remote", "--tags", "--refs", remote)
    return {line.split("refs/tags/", 1)[1]: line.split()[0]
            for line in out.splitlines() if "refs/tags/" in line}


def has_test_build(tags, commit):
    return any(tag.startswith("test-") and sha == commit for tag, sha in tags.items())


def run_powershell(script, *args):
    done = subprocess.run(["pwsh", "-NoProfile", "-File", str(script), *args],
                          capture_output=True, text=True, check=False)
    if done.returncode != 0:
        raise RuntimeError(f"{Path(script).name} failed: {(done.stderr or done.stdout).strip()[-400:]}")


def build_package(repo, commit, version, out_dir):
    """Package `commit` as test build `version`: JustAC from build.ps1 plus JustAC_Research
    from tools/install_research.ps1, both run on an extract of the commit. Returns the zip."""
    work = Path(tempfile.mkdtemp(prefix="justac-test-build-"))
    try:
        archive = work / "snapshot.zip"
        git(repo, "archive", "--format=zip", "-o", str(archive), commit)
        src = work / "src"
        with zipfile.ZipFile(archive) as handle:
            handle.extractall(src)
        toc = src / "JustAC.toc"
        text = toc.read_bytes().decode("utf-8")
        toc.write_bytes(with_version(text, version).encode("utf-8"))
        stamp = src / RESEARCH / "BuildStamp.lua"
        if stamp.parent.is_dir():
            stamp.write_text(
                "-- Written by tools/push_private_test.py for a test package. Do not edit.\n"
                "local DebugCommands = LibStub(\"JustAC-DebugCommands\", true)\n"
                f"if DebugCommands then DebugCommands._buildStamp = \"package={version} commit={commit[:8]}\" end\n",
                encoding="utf-8")
        run_powershell(src / "build.ps1")
        built = src / "dist" / f"JustAC-{version}.zip"
        if not built.is_file():
            raise RuntimeError(f"build.ps1 did not produce {built.name}")
        addons = work / "AddOns"
        with zipfile.ZipFile(built) as handle:
            handle.extractall(addons)
        if (src / RESEARCH).is_dir():
            run_powershell(src / "tools" / "install_research.ps1", "-AddOnsPath", str(addons))
        out_dir.mkdir(parents=True, exist_ok=True)
        target = out_dir / f"JustAC-{version}.zip"
        pending = out_dir / f".JustAC-{version}.zip.partial"
        with zipfile.ZipFile(pending, "w", zipfile.ZIP_DEFLATED) as handle:
            for path in sorted(addons.rglob("*")):
                if path.is_file():
                    handle.write(path, path.relative_to(addons).as_posix())
        os.replace(pending, target)
        return target
    finally:
        shutil.rmtree(work, ignore_errors=True)


def repo_slug(repo, remote):
    url = git(repo, "remote", "get-url", remote)
    match = re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?/?$", url)
    return match.group(1) if match else None


def publish_release(slug, tag, commit, package, version, notes):
    done = subprocess.run(["gh", "release", "create", tag, str(package), "--repo", slug,
                           "--target", commit, "--prerelease", "--title", f"JustAC {version}",
                           "--notes", notes], capture_output=True, text=True, check=False)
    if done.returncode != 0:
        raise RuntimeError(f"gh release create failed: {(done.stderr or done.stdout).strip()[-300:]}")
    return done.stdout.strip()


def normalized(url):
    url = url.strip().lower()
    url = re.sub(r"^git@github\.com:", "https://github.com/", url)
    return re.sub(r"(\.git)?/?$", "", url)


def remote_problem(repo, remote):
    """Why pushing to `remote` is unsafe, or None. Every URL the remote resolves to is checked:
    a push goes to the push URLs (pushurl, pushInsteadOf), which can differ from the fetch URL."""
    url = git(repo, "remote", "get-url", remote, check=False)
    if not url:
        return f"no '{remote}' remote; add the private repository as '{remote}' first"
    pushes = git(repo, "remote", "get-url", "--push", "--all", remote, check=False).splitlines()
    if not any(line.strip() for line in pushes):
        return f"could not read where a push to '{remote}' goes"
    origin = git(repo, "remote", "get-url", "origin", check=False)
    checked = set()
    for target in [url] + [line.strip() for line in pushes if line.strip()]:
        if normalized(target) in checked:
            continue
        checked.add(normalized(target))
        if origin and normalized(origin) == normalized(target):
            return f"'{remote}' points at the same repository as origin"
        match = re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?/?$", target)
        if not match:
            return f"'{remote}' is not a GitHub repository, so its visibility cannot be checked"
        done = subprocess.run(["gh", "repo", "view", match.group(1), "--json", "visibility",
                               "--jq", ".visibility"], capture_output=True, text=True, check=False)
        if done.returncode != 0:
            return f"could not check the visibility of {match.group(1)}: {done.stderr.strip()[-200:]}"
        if done.stdout.strip() != "PRIVATE":
            return f"{match.group(1)} is {done.stdout.strip() or 'unknown'}, not PRIVATE"
    return None


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--dry-run", action="store_true", help="build and show the snapshot; push nothing")
    ap.add_argument("--message", help="commit message (default: a dated snapshot line)")
    ap.add_argument("--remote", default="private")
    ap.add_argument("--branch", default="test")
    ap.add_argument("--local", default="private-test")
    ap.add_argument("--no-package", action="store_true", help="push the snapshot without a test build")
    ap.add_argument("--no-research", action="store_true",
                    help="allow a snapshot from a checkout that has no Debug/Research")
    args = ap.parse_args(argv)

    problem = remote_problem(ROOT, args.remote)
    if problem:
        print("refused: " + problem, file=sys.stderr)
        return 1
    research = (ROOT / RESEARCH).is_dir()
    if not research and not args.no_research:
        print(f"refused: this checkout has no {RESEARCH} (a worktree?), so the snapshot would remove it"
              " from the test branch; run from the main checkout or pass --no-research", file=sys.stderr)
        return 1
    if not args.dry_run:
        git(ROOT, "fetch", "--quiet", args.remote, args.branch, check=False)
    candidates = [c for c in (rev(ROOT, f"{args.remote}/{args.branch}"), rev(ROOT, args.local)) if c]
    previous = candidates[0] if candidates else None
    if len(candidates) == 2 and candidates[0] != candidates[1] and not is_ancestor(ROOT, candidates[1], candidates[0]):
        if is_ancestor(ROOT, candidates[0], candidates[1]):
            previous = candidates[1]   # local is ahead of the remote (an earlier failed push)
        else:
            print(f"refused: {args.local} and {args.remote}/{args.branch} have diverged; reconcile them first",
                  file=sys.stderr)
            return 1
    head = rev(ROOT, "HEAD")
    status = git(ROOT, "status", "--porcelain")
    message = args.message or ("Test snapshot of " + git(ROOT, "rev-parse", "--abbrev-ref", "HEAD")
                               + " at " + (head or "")[:8]
                               + (" with uncommitted changes" if status else "")
                               + (", Research included" if research else ", without Research"))
    commit, tree = build_snapshot(ROOT, previous, message)
    if commit is None:
        matches = f"the snapshot matches {args.remote}/{args.branch} ({previous[:8]})"
        if args.dry_run:
            print("nothing new: " + matches)
            return 0
        if args.no_package:
            if rev(ROOT, f"{args.remote}/{args.branch}") != previous:
                git(ROOT, "push", args.remote, f"{args.local}:{args.branch}")
                print(f"pushed {previous[:8]} to {args.remote}/{args.branch} (an earlier push had not gone through)")
            else:
                print("nothing new: " + matches)
            return 0
        try:
            built = has_test_build(remote_tags(ROOT, args.remote), previous)
        except RuntimeError as error:
            print(f"could not tell whether {previous[:8]} has a test build: {error}", file=sys.stderr)
            return 1
        if built:
            print("nothing new: " + matches)
            return 0
        commit = previous
        if rev(ROOT, f"{args.remote}/{args.branch}") != commit:
            # An earlier push failed after the local branch moved: finish it before building.
            git(ROOT, "push", args.remote, f"{args.local}:{args.branch}")
            print(f"pushed {commit[:8]} to {args.remote}/{args.branch} (an earlier push had not gone through)")
        print(f"no new snapshot: {commit[:8]} has no test build yet; building it")
        message = git(ROOT, "log", "-1", "--format=%s", commit)
    else:
        print(git(ROOT, "diff", "--stat", previous or EMPTY_TREE, commit) or "(no file changes)")
        print(f"snapshot {commit[:8]}: {message}")
        if args.dry_run:
            print(f"dry run: {args.local} and {args.remote}/{args.branch} unchanged")
            return 0
        git(ROOT, "branch", "-f", args.local, commit)
        git(ROOT, "push", args.remote, f"{args.local}:{args.branch}")
        git(ROOT, "branch", f"--set-upstream-to={args.remote}/{args.branch}", args.local, check=False)
        print(f"pushed {commit[:8]} to {args.remote}/{args.branch}")
        if args.no_package:
            return 0
    try:
        base = toc_version(git(ROOT, "show", f"{commit}:JustAC.toc"))
        number = next_build_number(remote_tags(ROOT, args.remote), base)
        version, tag = f"{base}-test.{number}", f"test-{base}.{number}"
        package = build_package(ROOT, commit, version, ROOT / "dist")
        print(f"built {package}")
        packaged = git(ROOT, "ls-tree", "-d", "--name-only", commit, RESEARCH)
        url = publish_release(repo_slug(ROOT, args.remote), tag, commit, package, version,
                              f"Test build {version} of {git(ROOT, 'rev-parse', '--abbrev-ref', 'HEAD')}"
                              f" at {(head or '')[:8]}, snapshot {commit[:8]}. "
                              + ("Includes JustAC_Research." if packaged else "JustAC only, no JustAC_Research.")
                              + f"\n\n{message}")
    except (RuntimeError, OSError, zipfile.BadZipFile) as error:
        print(f"pushed, but the test build failed: {error}", file=sys.stderr)
        return 1
    print(f"released {tag}: {url}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
