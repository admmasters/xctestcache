#!/usr/bin/env python3
"""Replay recent commits of a repo through `xctestcache explain` and, optionally,
a reference selector, and report where they differ.

Usage:
  scripts/replay.py <repo> [-n 20] [--reference 'python3 scripts/test-affected.py --dry-run --ui --base {base}']

The reference command runs at commit C with {base} = C~1. Its selections are read
from lines like "  - <path or name>" and compared by last path component; our
selections are compared by container basename (packages) or target name (projects).
Run it on a disposable worktree: it checks out each commit.
"""
import argparse, json, re, subprocess, sys
from pathlib import Path


def sh(args, cwd, check=True):
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True, check=check)


def key(target):
    container, name = target["container"], target["name"]
    return name if container.endswith((".xcodeproj", ".xcworkspace")) else Path(container).name


def main():
    p = argparse.ArgumentParser()
    p.add_argument("repo")
    p.add_argument("-n", type=int, default=20)
    p.add_argument("--reference")
    p.add_argument("--tool", default=str(Path(__file__).resolve().parent.parent / ".build/debug/xctestcache"))
    a = p.parse_args()
    repo = Path(a.repo).resolve()

    start = sh(["git", "rev-parse", "HEAD"], repo).stdout.strip()
    commits = sh(["git", "rev-list", "--first-parent", f"-n{a.n}", "HEAD"], repo).stdout.split()
    rows = []
    try:
        for c in commits:
            sh(["git", "checkout", "-q", "--detach", c], repo)
            r = sh([a.tool, "explain", "--base", f"{c}~1", "--head", c, "--json"], repo, check=False)
            if r.returncode != 0:
                rows.append({"commit": c[:7], "error": r.stderr.strip()[-300:]})
                continue
            res = json.loads(r.stdout)["result"]
            ours = {key(s["target"]) for s in res["selected"]}
            row = {
                "commit": c[:7],
                "subject": sh(["git", "log", "-1", "--format=%s", c], repo).stdout.strip()[:60],
                "files": len(res["changedFiles"]),
                "fullRun": res["fullRun"],
                "unowned": res["unownedFiles"][:5],
                "ours": sorted(ours),
            }
            if a.reference:
                out = sh(["/bin/sh", "-c", a.reference.format(base=f"{c}~1")], repo, check=False).stdout
                ref = {Path(m.group(1)).name for m in re.finditer(r"^\s+- (\S+)", out, re.M)}
                row["reference"] = sorted(ref)
                row["onlyReference"] = sorted(ref - ours)
                row["onlyOurs"] = sorted(ours - ref)
            rows.append(row)
    finally:
        sh(["git", "checkout", "-q", "--detach", start], repo)

    json.dump(rows, sys.stdout, indent=1)
    print()


if __name__ == "__main__":
    main()
